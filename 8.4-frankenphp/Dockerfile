FROM shinsenter/php:8.4-frankenphp

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN phpaddmod \
        imagick \
        swoole \
        xdebug \
    ;

COPY setup.sh /startup/00-setup
RUN chmod +x /startup/00-setup
