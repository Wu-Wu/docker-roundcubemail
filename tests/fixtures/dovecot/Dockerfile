# Minimal IMAP for the test stand (plaintext, single user).
# Alpine 3.24 ships dovecot 2.4; the fixture runs as numeric uid/gid 100 -
# the seed service chowns the volume accordingly, no vmail user is needed.
FROM alpine:3.24
RUN apk add --no-cache dovecot
COPY dovecot.conf /etc/dovecot/dovecot.conf
COPY users /etc/dovecot/users
EXPOSE 143
CMD ["dovecot", "-F", "-c", "/etc/dovecot/dovecot.conf"]
