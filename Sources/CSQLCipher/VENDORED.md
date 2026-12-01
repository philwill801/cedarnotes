# Vendored SQLCipher 4.20.0

Built from the official source tarball (github.com/sqlcipher/sqlcipher, tag
v4.20.0) with `./configure --disable-tcl --disable-readline && make sqlite3.c`.
Only the generated amalgamation (sqlite3.c, sqlite3.h) and licenses are
vendored. Compiled with SQLITE_HAS_CODEC + SQLCIPHER_CRYPTO_CC, which uses
Apple's CommonCrypto - no OpenSSL or other third-party crypto dependency.
