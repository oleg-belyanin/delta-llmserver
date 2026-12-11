#!/bin/sh
set -eu
write_listener() {
    case "$TLS_ENABLED" in
        true)
            echo "listen $1 ssl;"
            echo "ssl_certificate /certs/fullchain.pem;"
            echo "ssl_certificate_key /certs/privkey.pem;"
            echo "ssl_protocols TLSv1.2 TLSv1.3;"
            ;;
        false) return 0 ;;
        *) echo "TLS_ENABLED must be true or false" >&2; exit 1 ;;
    esac
}
write_listener 443 > /tmp/chat-tls.conf
write_listener 8443 > /tmp/api-tls.conf
case "$TLS_ENABLED" in
    true) echo "listen 9443 ssl;" > /tmp/litellm-ui-listen.conf ;;
    false) : > /tmp/litellm-ui-listen.conf ;;
esac
nginx -t
exec nginx -g 'daemon off;'
