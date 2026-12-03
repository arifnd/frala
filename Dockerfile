ARG IMAGE_TAG=latest

FROM dunglas/frankenphp:${IMAGE_TAG}

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

# PhpRedis 6.3.0 (latest stable on PECL) does not compile on PHP 8.6: the
# session save_path/INI APIs and several Zend macros changed. PhpRedis
# 6.4.0RC2 is the first release with PHP 8.6 support, so pin it there and keep
# the stable PECL release for every other PHP version.
# Switch back to plain "redis" once 6.4.0 (or newer) is stable on PECL.
RUN set -eux; \
    php_version="$(php -r 'printf("%d.%d", PHP_MAJOR_VERSION, PHP_MINOR_VERSION);')"; \
    redis_spec='redis'; \
    if [ "$php_version" = '8.6' ]; then \
        redis_spec='redis-6.4.0RC2'; \
    fi; \
    install-php-extensions \
        @composer \
        intl \
        pcntl \
        pdo_mysql \
        pdo_pgsql \
        "$redis_spec" \
        zip
