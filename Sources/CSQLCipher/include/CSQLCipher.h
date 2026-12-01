// Umbrella header for the CSQLCipher Swift module.
// sqlite3.h guards the codec API behind SQLITE_HAS_CODEC, and SwiftPM does
// not propagate this target's cSettings defines to Swift importers of the
// module (verified with control builds). Defining it here makes sqlite3_key
// and friends visible to Swift regardless of importer flags.
#ifndef CSQLCIPHER_H
#define CSQLCIPHER_H
#ifndef SQLITE_HAS_CODEC
#define SQLITE_HAS_CODEC
#endif
#include "sqlite3.h"
#endif
