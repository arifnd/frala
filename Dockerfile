ARG IMAGE_TAG=latest

FROM dunglas/frankenphp:${IMAGE_TAG}

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

# Use a pinned mlocati/install-php-extensions (IPE) release instead of the
# copy bundled in the base image. Older bundled copies drive the legacy
# PECL installer, and its configure answers shift on PhpRedis 6.4.0 because
# 6.4.0 added a phpser prompt; that makes it pass --enable-redis-phpser=yes
# on PHP < 8.6 and fail with "Cannot find php_phpser_api.h".
# IPE 0.14.1 supports PHP 8.2-8.6 and installs extensions from
# Composer/Packagist without relying on PEAR/PECL, so the same command works
# for every tag. PhpRedis 6.4.0 (stable) supports PHP 8.6, so no pin or
# --unsupported-extensions=force is needed.
# Update IPE_VERSION and IPE_SHA256 together when bumping IPE.
ARG IPE_VERSION=0.14.1
ARG IPE_SHA256=d897ac779496d5c4f71ca52bbe025fdc41aefeb9012a07b6217cefd8d1ba3cf5
RUN set -eux; \
    curl -fsSL -o /usr/local/bin/install-php-extensions \
        "https://github.com/mlocati/install-php-extensions/releases/download/${IPE_VERSION}/install-php-extensions"; \
    echo "${IPE_SHA256}  /usr/local/bin/install-php-extensions" | sha256sum -c -; \
    chmod +x /usr/local/bin/install-php-extensions; \
    install-php-extensions \
        --install-composer \
        intl \
        pcntl \
        pdo_mysql \
        pdo_pgsql \
        redis \
        zip
