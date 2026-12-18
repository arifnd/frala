ARG IMAGE_TAG=latest

FROM dunglas/frankenphp:${IMAGE_TAG}

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

# PHP 8.2-8.5 images still bundle PEAR/PECL, so the legacy installer works.
# PHP 8.6 images no longer bundle PEAR/PECL, and the legacy mlocati installer
# can no longer bootstrap PECL because PEAR is discontinued
# (install-pear-nozlib.phar now returns an empty 200 response).
# On PHP 8.6 only (covers both php8.6 and php8.6-alpine), use the successor
# project: it installs extensions from Composer/Packagist and doesn't rely on
# PEAR/PECL at all.
# PhpRedis 6.3.0 (latest stable) does not compile on PHP 8.6. 6.4.0RC3 is the
# latest release candidate with PHP 8.6 support. IPE 0.12.1 doesn't list redis
# as supported on PHP 8.6 yet, even though 6.4.0RC3 compiles and runs there,
# hence --unsupported-extensions=force.
# Switch back to plain "redis" once 6.4.0 (or newer) is stable.
RUN set -eux; \
    php_version="$(php -r 'printf("%d.%d", PHP_MAJOR_VERSION, PHP_MINOR_VERSION);')"; \
    if [ "$php_version" = '8.6' ]; then \
        curl -fsSL -o /usr/local/bin/install-php-extensions \
            https://github.com/mlocati/install-php-extensions/releases/download/0.12.1/install-php-extensions; \
        chmod +x /usr/local/bin/install-php-extensions; \
        install-php-extensions \
            --unsupported-extensions=force \
            --install-composer \
            intl \
            pcntl \
            pdo_mysql \
            pdo_pgsql \
            redis:6.4.0RC3 \
            zip; \
    else \
        install-php-extensions \
            @composer \
            intl \
            pcntl \
            pdo_mysql \
            pdo_pgsql \
            redis \
            zip; \
    fi
