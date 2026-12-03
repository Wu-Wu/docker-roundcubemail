# Minimal IMAP for the test stand (plaintext, single user).
# Alpine brings dovecot packaged with the vmail user (uid/gid 100), which the
# stand's static userdb and the seed service both rely on.
FROM alpine:3.21
RUN apk add --no-cache dovecot
COPY dovecot.conf /etc/dovecot/dovecot.conf
COPY users /etc/dovecot/users
EXPOSE 143
CMD ["dovecot", "-F", "-c", "/etc/dovecot/dovecot.conf"]
