#!/bin/bash

# Bash Strict Mode:
# -e  / -o errexit    :: Exit immediately if a command exits with a non-zero status.
# -E  / -o errtrace   :: Inherit ERR trap in functions, subshells, and substitutions (older shells may require -o errtrace instead of -E).
# -u  / -o nounset    :: Treat unset variables as an error and exit immediately.
# -o pipefail         :: Exit on error in pipeline.
# -x  / -o xtrace     :: Print each command and its arguments as they are executed (useful for debugging).
# -T  / -o functrace  :: Allow function tracing (used for DEBUG and RETURN traps within functions and sourced files).
#
# Optional:
# shopt -s inherit_errexit  :: Bash >= 4.4: ensures ERR trap inheritance in all cases
#
# Common practice:
# set -eEuo pipefail  # Strict mode (recommended)
set -eEuo pipefail

echo "=== Starting setup script ==="

# Helper function to check if a variable is enabled (yes/true/1)
is_enabled() {
	local var="${1}"
	[[ "${var,,}" =~ ^(yes|true|1)$ ]]
}

# Helper function to check if a variable is disabled (no/false/0 or empty)
is_disabled() {
	local var="${1}"
	[[ -z "${var}" || "${var,,}" =~ ^(no|false|0)$ ]]
}

# Helper function to check if user exists and is available
user_exists() {
	local username="${1}"
	if [[ -z "$username" ]]; then
		return 1
	fi
	getent passwd "$username" >/dev/null 2>&1
}

# Helper function to execute command as specific user with proper error handling
run_as_user() {
	local username="${1}"
	local command="${2}"
	local user_home="${3:-/home/${username}}"

	if ! user_exists "$username"; then
		echo "Error: User '$username' does not exist"
		return 1
	fi

	# Use su with explicit shell to bypass /sbin/nologin restrictions
	# This works even when the user has /sbin/nologin or /bin/false as shell
	# Always set PATH and HOME for consistent environment
	su -s /bin/bash "$username" -c "HOME=${user_home} PATH=\$PATH ${command}"
}

# Configure system locales based on environment variables
# Supports both enabling all locales or specific additional locales
setup_locales() {
	local WITH_ALL_LOCALES="${PHP_WITH_ALL_LOCALES:-no}"
	local EXTRA_LOCALES="${PHP_EXTRA_LOCALES:-}"

	echo "Starting locale configuration..."

	# Check if the locale system is available
	if ! command -v locale-gen >/dev/null 2>&1; then
		echo "Info: locale-gen not available in base image"

		# If specific locales are required, install the locales package
		if is_enabled "${WITH_ALL_LOCALES}" || [[ -n "${EXTRA_LOCALES}" ]]; then
			echo "Installing locales package for locale support..."
			pkg-add locales
		else
			echo "No extra locales requested, skipping locale setup"
			return 0
		fi
	fi

	# Now we manage the locales
	local LOCALES_FILE="/etc/locale.gen"
	local SUPPORTED_LOCALES_FILE="/usr/share/i18n/SUPPORTED"

	if is_enabled "${WITH_ALL_LOCALES}"; then
		echo "Enabling all available locales"
		if [[ -f "$SUPPORTED_LOCALES_FILE" ]]; then
			cp "$SUPPORTED_LOCALES_FILE" "$LOCALES_FILE"
		else
			echo "Warning: SUPPORTED locales file not found"
			return 1
		fi
	elif [[ -n "${EXTRA_LOCALES}" ]]; then
		echo "Enabling extra locales: ${EXTRA_LOCALES}"
		# Convert the list of comma/semicolon separated locales to newline separated
		# shellcheck disable=SC2001
		LOCALES_TO_ADD="$(sed 's/[,;]\s*/\n/g' <<<"$EXTRA_LOCALES")"
		while [[ -n "$LOCALES_TO_ADD" ]] && read -r locale; do
			if [[ -n "$locale" ]]; then
				echo "Adding locale: ${locale}"
				enable_locale "$locale"
			fi
		done <<<"$LOCALES_TO_ADD"
	fi

	# Generate locales if configuration file has been modified
	if [[ -f "$LOCALES_FILE" ]] && [[ -s "$LOCALES_FILE" ]]; then
		echo "Generating configured locales..."
		locale-gen
		echo "Locale generation completed"
	fi
}

# Enable a specific locale if supported by the system
enable_locale() {
	local locale="${1:?missing locale}"
	local LOCALES_FILE="/etc/locale.gen"
	local SUPPORTED_LOCALES_FILE="/usr/share/i18n/SUPPORTED"

	echo "Attempting to enable locale: ${locale}"

	if [[ ! -f "$SUPPORTED_LOCALES_FILE" ]]; then
		echo "Warning: SUPPORTED locales file not found"
		return 1
	fi

	# Check if the locale is supported by the system
	if ! grep -q -E "^${locale}(\s|$)" "$SUPPORTED_LOCALES_FILE"; then
		echo "Warning: Locale ${locale} is not supported in this system"
		return 1
	fi

	# Add locale to configuration if not already present
	if ! grep -q -E "^${locale}" "$LOCALES_FILE" 2>/dev/null; then
		echo "$locale" >>"$LOCALES_FILE"
		echo "Added locale: ${locale}"
	else
		echo "Locale ${locale} is already enabled"
	fi
}

# PHP extensions installation with comma-separated list support
# Usage: PHP_EXTENSIONS=imagick,mongodb,xdebug
#https://make.wordpress.org/hosting/handbook/handbook/server-environment/#php-extensions
install_php_extensions() {
	local extensions_to_install=()
	local failed_extensions=()
	local unsupported_extensions=()
	local requested_extensions="${PHP_EXTENSIONS:-}"

	echo "=== PHP Extensions Installation ==="

	# Define allowed extensions - only these can be installed for security
	# This whitelist prevents installation of potentially dangerous or unsupported extensions
	local allowed_extensions=(
		"grpc"
		"maxminddb"
		"mcrypt"
		"memcached"
		"mongodb"
		"pdo_dblib"
		"xdebug"
	)

	echo "Allowed extensions: ${allowed_extensions[*]}"

	# Function to check if extension is in the allowed list
	is_extension_allowed() {
		local ext="$1"
		local allowed_ext
		for allowed_ext in "${allowed_extensions[@]}"; do
			if [[ "$ext" == "$allowed_ext" ]]; then
				return 0
			fi
		done
		return 1
	}

	# Function to trim whitespace from string
	trim() {
		local var="$*"
		# Remove leading whitespace characters
		var="${var#"${var%%[![:space:]]*}"}"
		# Remove trailing whitespace characters
		var="${var%"${var##*[![:space:]]}"}"
		printf '%s' "$var"
	}

	# Check if any extensions are requested
	if [[ -z "$requested_extensions" ]]; then
		echo "No PHP extensions requested (PHP_EXTENSIONS variable is empty)"
		echo "=== PHP Extensions Installation Complete ==="
		return 0
	fi

	echo "Requested extensions: $requested_extensions"

	# Parse comma-separated list of extensions
	echo "Processing requested extensions..."
	IFS=',' read -ra extension_list <<<"$requested_extensions"

	for extension in "${extension_list[@]}"; do
		# Trim whitespace and convert to lowercase
		extension=$(trim "$extension")
		extension="${extension,,}"

		# Skip empty strings
		if [[ -z "$extension" ]]; then
			continue
		fi

		echo "Processing extension: $extension"

		# Security check: verify extension is in the allowed list
		if ! is_extension_allowed "$extension"; then
			echo "Warning: Extension '$extension' is not in the allowed list - skipping"
			unsupported_extensions+=("$extension")
			continue
		fi

		# Check if extension is already installed
		if php -m | grep -q "^$extension$"; then
			echo "Extension '$extension' is already installed - skipping"
		else
			echo "Extension '$extension' will be installed"
			extensions_to_install+=("$extension")
		fi
	done

	# Report any unsupported extension requests
	if [ ${#unsupported_extensions[@]} -gt 0 ]; then
		echo "Warning: The following extensions are not supported: ${unsupported_extensions[*]}"
		echo "Supported extensions are: ${allowed_extensions[*]}"
	fi

	# Install extensions if any are needed
	if [ ${#extensions_to_install[@]} -gt 0 ]; then
		echo "Installing ${#extensions_to_install[@]} PHP extension(s): ${extensions_to_install[*]}"

		# Install each extension individually for better error handling and logging
		for ext in "${extensions_to_install[@]}"; do
			echo "Installing extension: $ext"
			if phpaddmod "$ext"; then
				echo "✓ Successfully installed: $ext"
			else
				echo "✗ Failed to install: $ext"
				failed_extensions+=("$ext")
			fi
		done

		# Report installation results
		if [ ${#failed_extensions[@]} -gt 0 ]; then
			echo "Warning: Failed to install extensions: ${failed_extensions[*]}"
			echo "Installation completed with errors"
			return 1
		else
			echo "✓ All extensions installed successfully"
		fi
	else
		echo "No new PHP extensions to install"
	fi

	echo "=== PHP Extensions Installation Complete ==="
}

# Wait for dependent containers to be ready using wait-for-it script
# https://docs.docker.com/compose/startup-order/
echo "Checking for container dependencies..."
if [ -n "${PHP_WAITFORIT_CONTAINER_NAME:-}" ] && [ -n "${PHP_WAITFORIT_CONTAINER_PORT:-}" ]; then
	echo "Waiting for ${PHP_WAITFORIT_CONTAINER_NAME}:${PHP_WAITFORIT_CONTAINER_PORT} to be ready..."
	#https://git.eeqj.de/external/mailinabox/commit/1d6793d12434a407d47efa7dc276f63227ad29e5
	if curl https://raw.githubusercontent.com/vishnubob/wait-for-it/master/wait-for-it.sh --output /tmp/wait-for-it.sh -sS --fail >/dev/null 2>&1; then
		if [ "$(file -b --mime-type '/tmp/wait-for-it.sh')" == "text/x-shellscript" ]; then
			chmod +x /tmp/wait-for-it.sh
			echo "Executing wait-for-it script..."
			/tmp/wait-for-it.sh "${PHP_WAITFORIT_CONTAINER_NAME}":"${PHP_WAITFORIT_CONTAINER_PORT}" -t 0
			echo "✓ Container dependency check completed"
		fi
		rm /tmp/wait-for-it.sh
	else
		echo "Warning: Could not download wait-for-it script"
	fi
else
	echo "No container dependencies configured"
fi

# Set up locales if requested
#https://github.com/bitnami/bitnami-docker-moodle/pull/123
#https://github.com/bitnami/bitnami-docker-moodle/blob/master/3/debian-10/rootfs/opt/bitnami/scripts/locales/add-extra-locales.sh
#https://github.com/bitnami/bitnami-docker-moodle#installing-additional-language-packs
echo "Processing locale configuration..."
if is_enabled "${PHP_WITH_ALL_LOCALES:-}" || [[ -n "${PHP_EXTRA_LOCALES:-}" ]]; then
	setup_locales
else
	echo "No locale configuration requested, using system defaults"
fi

# Execute PHP extensions installation
echo "Starting PHP extensions installation process..."
install_php_extensions

# Configure ImageMagick security policy if imagick extension is requested
#https://www.baeldung.com/linux/imagemagick-security-policy
#https://askubuntu.com/a/1127265/543855
#https://stackoverflow.com/a/53180170/3929620
echo "Checking ImageMagick policy configuration..."
if [[ "${PHP_EXTENSIONS:-}" == *"imagick"* ]]; then
	echo "ImageMagick extension is requested, checking for policy rules..."
	if [[ -n "${PHP_IMAGICK_POLICY_RULES:-}" ]]; then
		echo "Applying custom ImageMagick policy rules..."
		policy_file=$(find /etc/ -type f -name "policy.xml" | grep -E "ImageMagick-[0-9]+/policy.xml")
		if [[ -n "${policy_file}" ]]; then
			echo "Found ImageMagick policy file: ${policy_file}"
			# `sed -i "/pattern/i text" file` (add `text` before `pattern` in `file`)
			# `sed -i "/pattern/a text" file` (add `text` after `pattern` in `file`)
			# `-i` stands for in-place editing of the file
			# `${VAR//pattern/replacement}` is bash syntax for replacing all occurrences of `pattern` with `replacement` in `VAR`
			# `$'\n'` represents a new line in bash
			sed -i "/<\/policymap>/i ${PHP_IMAGICK_POLICY_RULES//$'\n'/\\n}" "${policy_file}"
			echo "✓ ImageMagick policy rules applied successfully"
		else
			echo "Warning: ImageMagick policy file not found"
		fi
	else
		echo "No custom ImageMagick policy rules configured"
	fi
else
	echo "ImageMagick extension not requested, skipping policy configuration"
fi

echo "Fixing warning 'You are running Composer as \"root\", while \"/.composer\" is owned by \"www-data\"'..."
chown root:root /.composer

# Install Composer if version is specified
#https://www.cyberciti.biz/open-source/command-line-hacks/linux-run-command-as-different-user/
#https://stackoverflow.com/a/43878779/3929620
#https://bugzilla.redhat.com/show_bug.cgi?id=1245780
echo "Checking Composer installation requirements..."
if [ -n "${PHP_COMPOSER_VERSION:-}" ]; then
	echo "Installing Composer version: ${PHP_COMPOSER_VERSION}"
	curl -sS https://getcomposer.org/installer | php -- \
		--install-dir=/usr/local/bin \
		--filename=composer \
		--version="${PHP_COMPOSER_VERSION}" \
		;

	# Clean up composer cache directory
	rm -Rf ~/.composer
	echo "✓ Composer installed successfully"
else
	echo "No Composer version specified, skipping installation"
fi

# Configure GitHub token for Composer if provided
echo "Configuring Composer authentication..."
if [ -n "${GITHUB_TOKEN:-}" ]; then
	echo "Setting up GitHub OAuth token for Composer..."
	if composer config -g github-oauth.github.com "${GITHUB_TOKEN}"; then
		echo "✓ GitHub token configured for Composer"
	else
		echo "Warning: Failed to configure GitHub token for Composer"
		# Don't exit here, continue with the setup
	fi
else
	echo "No GitHub token provided, skipping authentication setup"
fi

# Update Composer if arguments are provided
#https://blog.martinhujer.cz/17-tips-for-using-composer-efficiently/
#https://github.com/composer/composer/issues/8913
if [ -n "${PHP_COMPOSER_ARG:-}" ]; then
	echo "Updating Composer with arguments: ${PHP_COMPOSER_ARG}"
	if composer self-update "${PHP_COMPOSER_ARG}"; then
		echo "✓ Composer updated successfully"
	else
		echo "Warning: Failed to update Composer"
	fi
fi

# Install global Composer libraries if specified
if [[ -n "${PHP_COMPOSER_GLOBAL_LIBS:-}" ]]; then
	echo "Installing global Composer libraries: ${PHP_COMPOSER_GLOBAL_LIBS}"
	if composer global require "${PHP_COMPOSER_GLOBAL_LIBS//,/ }"; then
		echo "✓ Global Composer libraries installed"
	else
		echo "Warning: Failed to install global Composer libraries"
	fi
fi

# Process Composer dependencies for specified paths
echo "Processing Composer dependencies for configured paths..."
IFS=',' read -ra paths <<<"${PHP_COMPOSER_PATHS:-}"
for path in "${paths[@]}"; do
	if [[ -n "$path" && -d "$path" ]]; then
		echo "Processing Composer dependencies in: ${path}"
		cd "${path}"

		# Use different optimization strategies based on environment
		if [ "${APP_ENV:-production}" = "production" ]; then
			echo "Production environment detected - optimizing for performance"
			#https://getcomposer.org/doc/articles/autoloader-optimization.md
			if composer update --optimize-autoloader --classmap-authoritative --no-dev --no-interaction; then
				echo "✓ Production Composer dependencies processed for ${path}"
			else
				echo "Warning: Failed to process production Composer dependencies for ${path}"
			fi
		else
			echo "Development environment detected - including dev dependencies"
			#https://github.com/composer/composer/issues/4892#issuecomment-328511850
			if composer update --optimize-autoloader --no-interaction; then
				if composer validate --no-check-all; then # --strict
					echo "✓ Development Composer dependencies processed for ${path}"
				else
					echo "Warning: Composer validation failed for ${path}"
				fi
			else
				echo "Warning: Failed to process development Composer dependencies for ${path}"
			fi
		fi
	elif [[ -n "$path" ]]; then
		echo "Warning: Path ${path} does not exist, skipping"
	fi
done

# Install WP-CLI if enabled
#https://wp-cli.org/it/#installazione
#https://github.com/tatemz/docker-wpcli/blob/master/Dockerfile
echo "Checking WP-CLI installation requirements..."
if is_enabled "${PHP_WP_CLI_ENABLED:-}"; then
	echo "Installing WP-CLI..."
	curl -o /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
	chmod +x /usr/local/bin/wp
	echo "✓ WP-CLI installed successfully"
else
	echo "WP-CLI installation not requested, skipping"
fi

echo "=== Setup script completed successfully ==="
