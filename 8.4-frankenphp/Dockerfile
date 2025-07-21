FROM shinsenter/php:8.4-frankenphp

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN pkg-add \
        # global
        locales \
        #FIXED "sh: 1: tput: not found" with kint-php
        ncurses-bin \
        vim \
        \
        # composer
        #https://docs.php.earth/docker/composer/
        #https://medium.com/@c.harrison/speedy-composer-installs-in-docker-builds-41eea6d0172b
        #https://blog.martinhujer.cz/17-tips-for-using-composer-efficiently/
        #https://github.com/composer/composer/issues/4892#issuecomment-328511850
        #https://getcomposer.org/doc/articles/autoloader-optimization.md
        #https://hackernoon.com/get-composer-to-run-on-docker-container-a-how-to-guide-y86g36z7
        git \
        # used in some projects with repositories -> type: svn
        subversion \
        \
    ;

RUN phpaddmod \
        imagick \
        soap \
        swoole \
    ;

COPY setup.sh /startup/00-setup
RUN chmod +x /startup/00-setup
