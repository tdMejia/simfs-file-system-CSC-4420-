#include <stdio.h>
#include "simfstypes.h"

/* File system operations */
void printfs(char *);
void initfs(char *);
/* use void with the simulated filesystem path and new filename.
 */
void createfile(char *, char *);

/*  use void with the simulated filesystem path and filename.
 */
void deletefile(char *, char *);

/*use void with the filesystem path, name, start, and length.
 */
void readfile(char *, char *, char *, char *);

/* use void with the filesystem path, name, start, and length.
 */
void writefile(char *, char *, char *, char *);

/* Internal functions */
FILE *openfs(char *filename, char *mode);
void closefs(FILE *fp);
