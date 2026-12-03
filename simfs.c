/* This program simulates a file system within an actual file. The
 * simulated file system has only one directory and two types of
 * metadata structures defined in simfstypes.h.
 */

/* Simfs is run as:
 * simfs -f myfs command args
 * where the -f option specifies the actual file that the simulated file system
 * will occupy, the command is the command to be run on the simulated file system,
 * and args represents the list of arguments for the command. Note that
 * different commands take different numbers of arguments.
 */

#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include "simfs.h"

// We use the ops array to match the file system command entered by the user.
#define MAXOPS  7
char *ops[MAXOPS] = {"initfs", "printfs", "createfile", "readfile",
                     "writefile", "deletefile", "info"};
int find_command(char *);

int
main(int argc, char **argv)
{
    int oc;       /* option character */
    int command_index;
    char *cmd;    /* command to run on the file system */
    char *fsname = NULL; /* name of the simulated file system file */

    char *usage_string = "Usage: simfs -f file cmd arg1 arg2 ...\n";

    /* Get and check the number of arguments */
    if(argc < 4) {
        fputs(usage_string, stderr);
        exit(1);
    }

    while((oc = getopt(argc, argv, "f:")) != -1) {
        switch(oc) {
        case 'f' :
            fsname = optarg;
            break;
        default:
            fputs(usage_string, stderr);
            exit(1);
        }
    }

    /* Require both option data and a command before indexing argv or dispatching. */
    if(fsname == NULL || optind >= argc) {
        /* print the usage string and exit unsuccessfully.
         */
        fputs(usage_string, stderr);
        exit(1);
    }

    /* Get the command name */
    cmd = argv[optind];
    optind++;

    /* Stop after find_command's diagnostic so an invalid command reports only once. */
    command_index = find_command(cmd);
    if(command_index == -1) {
        return EXIT_FAILURE;
    }

    switch(command_index) {
    case 0: /* initfs */
        initfs(fsname);
        break;
    case 1: /* printfs */
        printfs(fsname);
        break;
    case 2: /* createfile */
        /* Verify the filename exists before indexing argv. */
        if(optind >= argc) {
            /* report a missing filename and exit unsuccessfully.
             */
            fprintf(stderr, "Error: createfile: missing file name\n");
            exit(EXIT_FAILURE);
        }
        /* Pass the filesystem and requested filename to the operation. */
        createfile(fsname, argv[optind]);
        break;
    case 3: /* readfile */
        /* Verify all operands before indexing argv so missing arguments are safe. */
        if(argc - optind < 3) {
            /* identify readfile and report that arguments are missing.
             */
            fprintf(stderr, "Error: readfile: missing name, start, or length\n");
            exit(EXIT_FAILURE);
        }
        /* Pass the three command operands separately for validation by readfile. */
        readfile(fsname, argv[optind], argv[optind + 1], argv[optind + 2]);
        break;
    case 4: /* writefile */
        /* Verify all operands before indexing argv so missing arguments are safe. */
        if(argc - optind < 3) {
            /* identify writefile and report that arguments are missing.
             */
            fprintf(stderr, "Error: writefile: missing name, start, or length\n");
            exit(EXIT_FAILURE);
        }
        /* Pass the three command operands separately for validation by writefile. */
        writefile(fsname, argv[optind], argv[optind + 1], argv[optind + 2]);
        break;
    case 5: /* deletefile */
        /* Verify the filename exists before indexing argv. */
        if(optind >= argc) {
            /* report a missing filename and exit unsuccessfully.
             */
            fprintf(stderr, "Error: deletefile: missing file name\n");
            exit(EXIT_FAILURE);
        }
        /* Pass the filesystem and requested filename to the operation. */
        deletefile(fsname, argv[optind]);
        break;
    default:
        fprintf(stderr, "Error: Invalid command\n");
        exit(1);
    }

    return 0;
}

/* Returns an integer corresponding to the file system command that
 * is going to be executed
 */
int
find_command(char *cmd)
{
    int i;
    for(i = 0; i < MAXOPS; i++) {
        if ((strncmp(cmd, ops[i], strlen(ops[i]))) == 0) {
            return i;
        }
    }
    fprintf(stderr, "Error: Command %s not found\n", cmd);
    return -1;
}
