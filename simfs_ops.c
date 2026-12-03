/* This file contains functions that are not part of the visible interface.
 * So they are essentially helper functions.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdint.h>
#include <sys/types.h>
#include <unistd.h>
#include "simfs.h"

static const char *current_operation = "openfs";

/* use short messages that identify createfile and the failure.
 */

/* Internal helper functions first.
 */

FILE *
openfs(char *filename, char *mode)
{
    FILE *fp;
    if((fp = fopen(filename, mode)) == NULL) {
        fprintf(stderr, "Error: %s: could not open the simulated file system\n",
                current_operation);
        exit(EXIT_FAILURE);
    }
    return fp;
}

void
closefs(FILE *fp)
{
    if(fclose(fp) != 0) {
        fprintf(stderr, "Error: %s: could not close the simulated file system\n",
                current_operation);
        exit(EXIT_FAILURE);
    } 
}

/* File system operations: creating, deleting, reading from, and writing to files.
 */

/* Report a createfile error and close the filesystem before exiting. */
static void
createfile_error(FILE *fp, const char *message)
{
    fprintf(stderr, "Error: createfile: %s\n", message);
    if(fp != NULL) {
        closefs(fp);
    }
    exit(EXIT_FAILURE);
}

/* Add an empty directory entry without changing fnodes or data blocks. */
void
createfile(char *filename, char *name)
{
    fentry files[MAXFILES];
    FILE *fp;
    size_t name_length;
    int i;
    int unused_slot = -1;

    /* Select the operation name so failures inside openfs/closefs stay specific. */
    current_operation = "createfile";

    /* Measure the name before copying so the fixed-size field cannot overflow. */
    name_length = strlen(name);
    /* Reject names that leave no room for the terminating NUL. */
    if(name_length >= sizeof(files[0].name)) {
        createfile_error(NULL, "file name is too long");
    }

    /* An empty name is indistinguishable from an unused directory slot. */
    /* An empty-string namreject it to preserve the unused-slot convention.
     */
    if(name_length == 0) {
        createfile_error(NULL, "file name is empty");
    }

    /* Open without truncating the existing simulated filesystem. */
    /* use r+ for reading and updating the existing file.
     */
    fp = openfs(filename, "r+");

    /* Load the directory first so every validation finishes before mutation. */
    /* read the full fentry array, then write only the selected slot.
     */
    if(fread(files, sizeof(fentry), MAXFILES, fp) != MAXFILES) {
        createfile_error(fp, "could not read file entries");
    }

    /* Reject duplicates and remember the first available directory slot. */
    for(i = 0; i < MAXFILES; i++) {
        if(files[i].name[0] == '\0') {
            if(unused_slot == -1) {
                unused_slot = i;
            }
        } else if(strncmp(files[i].name, name, sizeof(files[i].name)) == 0) {
            /*reject duplicates to keep directory names unique.
             */
            createfile_error(fp, "a file with that name already exists");
        }
    }

    /* Do not write anything if the directory has no free entry. */
    if(unused_slot == -1) {
        createfile_error(fp, "no unused file entries remain");
    }

    /* Construct the empty entry in memory before seeking to its on-disk slot. */
    memset(files[unused_slot].name, 0, sizeof(files[unused_slot].name));
    memcpy(files[unused_slot].name, name, name_length + 1);
    files[unused_slot].size = 0;
    files[unused_slot].firstblock = -1;

    /* Position the stream only after all input and directory checks pass. */
    if(fseek(fp, (long) unused_slot * (long) sizeof(fentry), SEEK_SET) != 0) {
        createfile_error(fp, "could not seek to the file entry");
    }

    /* Persist exactly one directory entry, leaving fnodes and data untouched. */
    if(fwrite(&files[unused_slot], sizeof(fentry), 1, fp) != 1) {
        createfile_error(fp, "could not write the file entry");
    }

    /* Close the filesystem after the successful directory update. */
    closefs(fp);
}

/* Find a directory entry without treating an embedded NUL as a normal name. */
static int
findfile(fentry files[MAXFILES], const char *name)
{
    int i;

    if(strlen(name) >= sizeof(files[0].name)) {
        return -1;
    }

    for(i = 0; i < MAXFILES; i++) {
        if(files[i].name[0] != '\0' &&
           strncmp(files[i].name, name, sizeof(files[i].name)) == 0) {
            return i;
        }
    }
    return -1;
}

enum {
    CHAIN_VALID = 0,
    CHAIN_BAD_INDEX,
    CHAIN_LOOP,
    CHAIN_BAD_NODE
};

static int collect_file_chain(fnode fnodes[MAXBLOCKS], int firstblock,
                              int reserved_last, short chain[MAXBLOCKS],
                              size_t *chain_length);

/* Report a deletefile error and close the filesystem before exiting. */
static void
deletefile_error(FILE *fp, const char *message)
{
    fprintf(stderr, "Error: deletefile: %s\n", message);
    if(fp != NULL) {
        closefs(fp);
    }
    exit(EXIT_FAILURE);
}

/* use void with the simulated filesystem path and filename.
 */
void
deletefile(char *filename, char *name)
{
    fentry files[MAXFILES];
    fnode fnodes[MAXBLOCKS];
    char zerobuf[BLOCKSIZE];
    FILE *fp;
    int entry_index = -1;
    int i;
    int metadata_size;
    int data_offset;
    int padding;
    short chain[MAXBLOCKS];
    size_t chain_length = 0;
    int reserved_last;
    int chain_status;

    /* Name it before opening so openfs/closefs failures identify deletefile. */
    current_operation = "deletefile";

    /* use r+ for reading and updating the existing file. */
    fp = openfs(filename, "r+");

    /* read the whole fentry array so validation is one-time.
     */
    if(fread(files, sizeof(fentry), MAXFILES, fp) != MAXFILES) {
        deletefile_error(fp, "could not read file entries");
    }

    /* read the whole fnode array so the chain can be validated first.
     */
    if(fread(fnodes, sizeof(fnode), MAXBLOCKS, fp) != MAXBLOCKS) {
        deletefile_error(fp, "could not read file nodes");
    }

    entry_index = findfile(files, name);
    if(entry_index == -1) {
        deletefile_error(fp, "file not found");
    }

    /* Reuse the shared validator so corrupt indexes and loops are handled uniformly. */
    metadata_size = sizeof(fentry) * MAXFILES + sizeof(fnode) * MAXBLOCKS;
    reserved_last = (metadata_size - 1) / BLOCKSIZE;
    chain_status = collect_file_chain(fnodes, files[entry_index].firstblock,
                                      reserved_last, chain, &chain_length);
    if(chain_status == CHAIN_BAD_INDEX) {
        deletefile_error(fp, "corrupted chain: fnode index out of range");
    }
    if(chain_status == CHAIN_LOOP) {
        deletefile_error(fp, "corrupted chain: fnode chain contains a loop");
    }
    if(chain_status == CHAIN_BAD_NODE) {
        deletefile_error(fp, "corrupted chain: fnode is free or reserved");
    }

    /* Zero bytes in memory once; the actual writes occur only after validation. */
    memset(zerobuf, 0, sizeof(zerobuf));

    /*zero data, mark fnodes free, then clear the fentry.
     */
    padding = (BLOCKSIZE - (metadata_size % BLOCKSIZE)) % BLOCKSIZE;
    data_offset = metadata_size + padding;

    for(i = 0; i < (int) chain_length; i++) {
        if(fseek(fp, (long) data_offset + (long) chain[i] * (long) BLOCKSIZE,
                 SEEK_SET) != 0) {
            deletefile_error(fp, "could not seek to a data block");
        }
        if(fwrite(zerobuf, 1, BLOCKSIZE, fp) != BLOCKSIZE) {
            deletefile_error(fp, "could not zero a data block");
        }
    }

    /* Mark each visited fnode free using initfs's blockindex convention. */
    for(i = 0; i < (int) chain_length; i++) {
        fnodes[chain[i]].blockindex = (short) (-chain[i]);
        fnodes[chain[i]].nextblock = -1;
    }

    if(fseek(fp, (long) (sizeof(fentry) * MAXFILES), SEEK_SET) != 0) {
        deletefile_error(fp, "could not seek to the fnode array");
    }
    if(fwrite(fnodes, sizeof(fnode), MAXBLOCKS, fp) != MAXBLOCKS) {
        deletefile_error(fp, "could not write file nodes");
    }

    memset(files[entry_index].name, 0, sizeof(files[entry_index].name));
    files[entry_index].size = 0;
    files[entry_index].firstblock = -1;

    if(fseek(fp, (long) entry_index * (long) sizeof(fentry), SEEK_SET) != 0) {
        deletefile_error(fp, "could not seek to the file entry");
    }
    if(fwrite(&files[entry_index], sizeof(fentry), 1, fp) != 1) {
        deletefile_error(fp, "could not write the file entry");
    }

    closefs(fp);
}

/* Parse an unsigned-short-sized decimal operand without accepting negatives. */
static int
parse_file_size_argument(const char *text, size_t *value)
{
    char *end;
    uintmax_t parsed;

    /* Reject empty and negative strings before strtoumax can accept a sign. */
    if(text[0] == '\0' || text[0] == '-') {
        return 0;
    }

    /* strtoumax detects numeric overflow; the end pointer rejects trailing text. */
    errno = 0;
    parsed = strtoumax(text, &end, 10);
    if(errno == ERANGE || end == text || *end != '\0' ||
       parsed > (uintmax_t) USHRT_MAX) {
        return 0;
    }

    *value = (size_t) parsed;
    return 1;
}

/* Collect and validate a complete chain before callers rely on its block order. */
static int
collect_file_chain(fnode fnodes[MAXBLOCKS], int firstblock, int reserved_last,
                   short chain[MAXBLOCKS], size_t *chain_length)
{
    int seen[MAXBLOCKS];
    int current = firstblock;
    int i;

    /* A fresh visitation map prevents a corrupt cycle from looping forever. */
    for(i = 0; i < MAXBLOCKS; i++) {
        seen[i] = 0;
    }
    *chain_length = 0;

    while(current != -1) {
        if(current < 0 || current >= MAXBLOCKS) {
            return CHAIN_BAD_INDEX;
        }
        if(seen[current]) {
            return CHAIN_LOOP;
        }
        if(current <= reserved_last || fnodes[current].blockindex != current) {
            return CHAIN_BAD_NODE;
        }
        if(*chain_length >= (size_t) MAXBLOCKS) {
            return CHAIN_BAD_INDEX;
        }

        seen[current] = 1;
        chain[(*chain_length)++] = (short) current;
        current = fnodes[current].nextblock;
    }
    return CHAIN_VALID;
}

/* Report one writefile error and release resources without adding stderr output. */
static void
writefile_error(FILE *fp, unsigned char *input, unsigned char *original,
                unsigned char *updated, const char *message)
{
    if(fp != NULL && fclose(fp) != 0) {
        message = "could not close the simulated file system after an error";
    }
    free(input);
    free(original);
    free(updated);
    fprintf(stderr, "Error: writefile: %s\n", message);
    exit(EXIT_FAILURE);
}

/* use one writefile-prefixed message describing each failure.
 */

/* Restore a complete pre-write image after a failed staged update. */
static int
restore_writefile_image(FILE *fp, const unsigned char *original,
                        size_t original_size, long original_length)
{
    int descriptor;

    /* Clear the earlier stream error so rollback can attempt fresh operations. */
    clearerr(fp);
    if(fseek(fp, 0L, SEEK_SET) != 0) {
        return 0;
    }
    if(original_size != 0 &&
       fwrite(original, 1, original_size, fp) != original_size) {
        return 0;
    }
    if(fflush(fp) != 0) {
        return 0;
    }

    /* Truncate any partially written extension so the original length is restored. */
    descriptor = fileno(fp);
    if(descriptor < 0 || ftruncate(descriptor, (off_t) original_length) != 0) {
        return 0;
    }
    return 1;
}

/* Write bytes to a file beginning at a byte offset, allocating file blocks as needed. */
void
writefile(char *filename, char *name, char *start_text, char *length_text)
{
    fentry files[MAXFILES];
    fnode fnodes[MAXBLOCKS];
    FILE *fp;
    unsigned char *input = NULL;
    unsigned char *original = NULL;
    unsigned char *updated = NULL;
    size_t start;
    size_t length;
    size_t input_read = 0;
    size_t original_size;
    size_t working_size;
    size_t metadata_size;
    size_t data_base;
    size_t required_blocks;
    size_t old_required_blocks;
    size_t old_file_size;
    size_t chain_length = 0;
    size_t additional_blocks;
    size_t free_count = 0;
    size_t new_count = 0;
    size_t new_indices[MAXBLOCKS];
    short chain[MAXBLOCKS];
    int entry_index;
    int reserved_last;
    int chain_status;
    int i;
    long file_length;
    uintmax_t end_position;
    size_t copied;
    size_t block_position;
    size_t within_block;
    size_t physical_index;
    size_t physical_offset;
    size_t copy_amount;
    size_t block_end;
    int rollback_ok;

    /* Parse both operands before allocating or touching the filesystem. */
    /* use strtoumax and reject signs, overflow, and trailing text.
     */
    if(!parse_file_size_argument(start_text, &start)) {
        writefile_error(NULL, input, original, updated, "invalid or out-of-range start");
    }
    if(!parse_file_size_argument(length_text, &length)) {
        writefile_error(NULL, input, original, updated, "invalid or out-of-range length");
    }

    /* Read the complete requested input first so short stdin cannot partially write. */
    if(length != 0) {
        input = (unsigned char *) malloc(length);
        if(input == NULL) {
            writefile_error(NULL, input, original, updated, "could not allocate input buffer");
        }
        while(input_read < length) {
            size_t amount = fread(input + input_read, 1, length - input_read, stdin);
            input_read += amount;
            if(ferror(stdin)) {
                writefile_error(NULL, input, original, updated, "could not read input from stdin");
            }
            if(amount == 0) {
                writefile_error(NULL, input, original, updated, "stdin ended before the requested length");
            }
        }
    }

    /* Open for binary update without truncating the existing filesystem. */
    /* use r+b, which opens for reading and writing without truncation.
     */
    fp = fopen(filename, "r+b");
    if(fp == NULL) {
        writefile_error(NULL, input, original, updated, "could not open the simulated file system");
    }

    /* Snapshot the original bytes so every validation remains read-only and writes can roll back. */
    if(fseek(fp, 0L, SEEK_END) != 0) {
        writefile_error(fp, input, original, updated, "could not seek to the end of the filesystem");
    }
    file_length = ftell(fp);
    if(file_length < 0 || (uintmax_t) file_length > (uintmax_t) SIZE_MAX) {
        writefile_error(fp, input, original, updated, "could not determine filesystem size");
    }
    original_size = (size_t) file_length;
    original = (unsigned char *) malloc(original_size == 0 ? 1 : original_size);
    if(original == NULL) {
        writefile_error(fp, input, original, updated, "could not allocate filesystem snapshot");
    }
    if(fseek(fp, 0L, SEEK_SET) != 0) {
        writefile_error(fp, input, original, updated, "could not seek to the start of the filesystem");
    }
    if(original_size != 0 &&
       fread(original, 1, original_size, fp) != original_size) {
        writefile_error(fp, input, original, updated, "could not read the filesystem image");
    }

    /* Derive the aligned data-region start exactly as initfs and printfs do. */
    metadata_size = sizeof(fentry) * MAXFILES + sizeof(fnode) * MAXBLOCKS;
    if(original_size < metadata_size) {
        writefile_error(fp, input, original, updated, "filesystem metadata is incomplete");
    }
    data_base = metadata_size +
        ((BLOCKSIZE - (metadata_size % BLOCKSIZE)) % BLOCKSIZE);
    if(original_size < data_base) {
        writefile_error(fp, input, original, updated, "filesystem data alignment is incomplete");
    }
    if(data_base > (size_t) LONG_MAX) {
        writefile_error(fp, input, original, updated, "filesystem layout exceeds supported offsets");
    }

    /* Load metadata into memory so every directory and chain check precedes disk changes. */
    /*  load both arrays, edit in memory, then stage the complete image.
     */
    memcpy(files, original, sizeof(files));
    memcpy(fnodes, original + sizeof(files), sizeof(fnodes));

    /* Reuse the directory lookup helper so name matching stays consistent. */
    entry_index = findfile(files, name);
    if(entry_index == -1) {
        writefile_error(fp, input, original, updated, "file not found");
    }

    /* Require the start to be within the current file, allowing start == size for append. */
    if(start > (size_t) files[entry_index].size) {
        writefile_error(fp, input, original, updated, "start is beyond the current file size");
    }
    old_file_size = (size_t) files[entry_index].size;

    /* Check the resulting size before converting it to the on-disk unsigned-short field. */
    end_position = (uintmax_t) start + (uintmax_t) length;
    if(end_position > (uintmax_t) USHRT_MAX) {
        writefile_error(fp, input, original, updated, "new file size exceeds the supported range");
    }
    if(end_position > (uintmax_t) files[entry_index].size) {
        files[entry_index].size = (unsigned short) end_position;
    }

    /* Validate the existing chain and record its order for offset-based copying. */
    reserved_last = (int) ((metadata_size - 1) / BLOCKSIZE);
    chain_status = collect_file_chain(fnodes, files[entry_index].firstblock,
                                      reserved_last, chain, &chain_length);
    if(chain_status == CHAIN_BAD_INDEX) {
        writefile_error(fp, input, original, updated, "file chain contains an invalid fnode index");
    }
    if(chain_status == CHAIN_LOOP) {
        writefile_error(fp, input, original, updated, "file chain contains a loop");
    }
    if(chain_status == CHAIN_BAD_NODE) {
        writefile_error(fp, input, original, updated, "file chain references a free or reserved fnode");
    }

    /* Reject metadata whose chain cannot hold the bytes already claimed by its size. */
    old_required_blocks = old_file_size / BLOCKSIZE +
        ((old_file_size % BLOCKSIZE) != 0);
    if(chain_length < old_required_blocks) {
        writefile_error(fp, input, original, updated, "file chain is shorter than its recorded size");
    }

    /* Count required blocks and free data fnodes before selecting any for allocation. */
    required_blocks = (size_t) files[entry_index].size / BLOCKSIZE +
        (((size_t) files[entry_index].size % BLOCKSIZE) != 0);
    additional_blocks = required_blocks > chain_length ?
        required_blocks - chain_length : 0;
    for(i = reserved_last + 1; i < MAXBLOCKS; i++) {
        if(fnodes[i].blockindex < 0) {
            free_count++;
        }
    }
    if(free_count < additional_blocks) {
        writefile_error(fp, input, original, updated, "not enough free file blocks");
    }

    /* Select the lowest available fnode indexes to keep allocation deterministic. */
    /* allocate the lowest available indexes in order.
     */
    for(i = reserved_last + 1; i < MAXBLOCKS && new_count < additional_blocks; i++) {
        if(fnodes[i].blockindex < 0) {
            new_indices[new_count++] = (size_t) i;
        }
    }

    /* A zero-length request validates normally but changes neither data nor metadata. */
    /* treat length zero as a validated no-op.
     */
    if(length == 0) {
        if(fclose(fp) != 0) {
            fp = NULL;
            writefile_error(NULL, input, original, updated, "could not close the simulated file system");
        }
        free(input);
        free(original);
        free(updated);
        return;
    }

    /* Attach the selected blocks only in memory so allocation is still reversible. */
    for(i = 0; i < (int) new_count; i++) {
        int node = (int) new_indices[i];
        fnodes[node].blockindex = (short) node;
        fnodes[node].nextblock = -1;
        if(chain_length == 0) {
            files[entry_index].firstblock = (short) node;
        } else {
            fnodes[chain[chain_length - 1]].nextblock = (short) node;
        }
        chain[chain_length++] = (short) node;
    }

    /* Size the staged image to include every complete new block and the final write block. */
    working_size = original_size;
    for(i = 0; i < (int) new_count; i++) {
        physical_index = new_indices[i];
        if(physical_index >= (SIZE_MAX - data_base) / BLOCKSIZE) {
            writefile_error(fp, input, original, updated, "filesystem block offset is out of range");
        }
        block_end = data_base + (physical_index + 1) * BLOCKSIZE;
        if(block_end > working_size) {
            working_size = block_end;
        }
    }
    block_position = start / BLOCKSIZE;
    physical_index = (size_t) chain[block_position];
    if(physical_index >= (SIZE_MAX - data_base) / BLOCKSIZE) {
        writefile_error(fp, input, original, updated, "filesystem block offset is out of range");
    }
    block_end = data_base + (physical_index + 1) * BLOCKSIZE;
    if(block_end > working_size) {
        working_size = block_end;
    }
    if(working_size > (size_t) LONG_MAX) {
        writefile_error(fp, input, original, updated, "filesystem image exceeds supported offsets");
    }

    /* Copy the snapshot and zero newly allocated blocks before overlaying the input bytes. */
    updated = (unsigned char *) malloc(working_size == 0 ? 1 : working_size);
    if(updated == NULL) {
        writefile_error(fp, input, original, updated, "could not allocate updated filesystem image");
    }
    memcpy(updated, original, original_size);
    if(working_size > original_size) {
        memset(updated + original_size, 0, working_size - original_size);
    }
    for(i = 0; i < (int) new_count; i++) {
        physical_offset = data_base + new_indices[i] * BLOCKSIZE;
        memset(updated + physical_offset, 0, BLOCKSIZE);
    }

    /* Map each logical file position through the chain because physical blocks need not be adjacent. */
    copied = 0;
    while(copied < length) {
        size_t logical_position = start + copied;
        block_position = logical_position / BLOCKSIZE;
        within_block = logical_position % BLOCKSIZE;
        physical_index = (size_t) chain[block_position];
        physical_offset = data_base + physical_index * BLOCKSIZE + within_block;
        copy_amount = BLOCKSIZE - within_block;
        if(copy_amount > length - copied) {
            copy_amount = length - copied;
        }
        memcpy(updated + physical_offset, input + copied, copy_amount);
        copied += copy_amount;
    }

    /* Persist the changed metadata in the staged image, leaving the disk untouched until now. */
    memcpy(updated, files, sizeof(files));
    memcpy(updated + sizeof(files), fnodes, sizeof(fnodes));

    /* Write one complete staged image; the original snapshot supports rollback on I/O failure. */
    /*  write the staged image once, then restore the snapshot if writing fails.
     */
    if(fseek(fp, 0L, SEEK_SET) != 0) {
        writefile_error(fp, input, original, updated, "could not seek to write the filesystem image");
    }
    if(fwrite(updated, 1, working_size, fp) != working_size) {
        rollback_ok = restore_writefile_image(fp, original, original_size, file_length);
        writefile_error(fp, input, original, updated,
                        rollback_ok ? "could not write the filesystem image" :
                        "filesystem write failed and rollback could not restore the original image");
    }
    if(fflush(fp) != 0) {
        rollback_ok = restore_writefile_image(fp, original, original_size, file_length);
        writefile_error(fp, input, original, updated,
                        rollback_ok ? "could not flush the filesystem image" :
                        "filesystem flush failed and rollback could not restore the original image");
    }

    /* Check close separately because a delayed close error also invalidates the update. */
    if(fclose(fp) != 0) {
        FILE *restore_fp = fopen(filename, "r+b");
        rollback_ok = 0;
        if(restore_fp != NULL) {
            rollback_ok = restore_writefile_image(restore_fp, original, original_size, file_length);
            if(fclose(restore_fp) != 0) {
                rollback_ok = 0;
            }
        }
        fp = NULL;
        writefile_error(NULL, input, original, updated,
                        rollback_ok ? "could not close the simulated file system" :
                        "filesystem close failed and rollback could not restore the original image");
    }

    /* Release every allocation after a successful, flushed update. */
    free(input);
    free(original);
    free(updated);
}

/* Report one readfile error and release resources without adding stderr output. */
static void
readfile_error(FILE *fp, unsigned char *output, const char *message)
{
    if(fp != NULL && fclose(fp) != 0) {
        message = "could not close the simulated file system after an error";
    }
    free(output);
    fprintf(stderr, "Error: readfile: %s\n", message);
    exit(EXIT_FAILURE);
}

/* use one readfile-prefixed message describing each failure.
 */

/* Print an exact byte range after validating and buffering the complete request. */
void
readfile(char *filename, char *name, char *start_text, char *length_text)
{
    fentry files[MAXFILES];
    fnode fnodes[MAXBLOCKS];
    FILE *fp;
    unsigned char *output = NULL;
    unsigned char empty_output = 0;
    size_t start;
    size_t length;
    size_t file_size;
    size_t metadata_size;
    size_t padding;
    size_t data_base;
    size_t chain_length = 0;
    size_t required_blocks;
    size_t copied = 0;
    size_t logical_position;
    size_t block_position;
    size_t within_block;
    size_t amount;
    size_t physical_index;
    int entry_index;
    int reserved_last;
    int chain_status;
    short chain[MAXBLOCKS];
    uintmax_t end_position;
    uintmax_t data_offset;

    /* Parse both operands first so malformed values cannot affect filesystem access. */
    /*  reuse strtoumax parsing with overflow and trailing-text checks.
     */
    if(!parse_file_size_argument(start_text, &start)) {
        readfile_error(NULL, output, "invalid or out-of-range start");
    }
    if(!parse_file_size_argument(length_text, &length)) {
        readfile_error(NULL, output, "invalid or out-of-range length");
    }

    /* Open read-only so this command cannot modify the simulated filesystem. */
    /*  use rb to open the existing image only for reading.
     */
    current_operation = "readfile";
    fp = openfs(filename, "rb");

    /* Read metadata completely because name and chain checks must precede output. */
    /*  load the complete fentry and fnode arrays into memory.
     */
    if(fread(files, sizeof(fentry), MAXFILES, fp) != MAXFILES) {
        readfile_error(fp, output, "could not read file entries");
    }
    if(fread(fnodes, sizeof(fnode), MAXBLOCKS, fp) != MAXBLOCKS) {
        readfile_error(fp, output, "could not read file nodes");
    }

    /* Compute the aligned data base just as initfs and printfs do. */
    metadata_size = sizeof(fentry) * MAXFILES + sizeof(fnode) * MAXBLOCKS;
    padding = (BLOCKSIZE - (metadata_size % BLOCKSIZE)) % BLOCKSIZE;
    if(metadata_size > SIZE_MAX - padding) {
        readfile_error(fp, output, "filesystem data offset is out of range");
    }
    data_base = metadata_size + padding;

    /* Reuse the shared directory lookup to keep name matching consistent. */
    entry_index = findfile(files, name);
    if(entry_index == -1) {
        readfile_error(fp, output, "file not found");
    }
    file_size = (size_t) files[entry_index].size;

    /* The wide sum prevents overflow before checking both ends of the requested range. */
    end_position = (uintmax_t) start + (uintmax_t) length;
    /* allow start == size only for an empty range; emit no data.
     */
    if(start > file_size || end_position > (uintmax_t) file_size) {
        readfile_error(fp, output, "requested range is outside the file");
    }

    /* Validate the complete chain first so corruption never produces partial output. */
    reserved_last = (int) ((metadata_size - 1) / BLOCKSIZE);
    chain_status = collect_file_chain(fnodes, files[entry_index].firstblock,
                                      reserved_last, chain, &chain_length);
    if(chain_status == CHAIN_BAD_INDEX) {
        readfile_error(fp, output, "file chain contains an invalid fnode index");
    }
    if(chain_status == CHAIN_LOOP) {
        readfile_error(fp, output, "file chain contains a loop");
    }
    if(chain_status == CHAIN_BAD_NODE) {
        readfile_error(fp, output, "file chain references a free or reserved fnode");
    }
    required_blocks = file_size / BLOCKSIZE + ((file_size % BLOCKSIZE) != 0);
    if(chain_length < required_blocks) {
        readfile_error(fp, output, "file chain is shorter than its recorded size");
    }

    /* Read all requested bytes into memory before writing any of them to stdout. */
    /*  buffer the full range so data I/O errors cannot print a short result.
     */
    if(length != 0) {
        output = (unsigned char *) malloc(length);
        if(output == NULL) {
            readfile_error(fp, output, "could not allocate output buffer");
        }
    }
    while(copied < length) {
        logical_position = start + copied;
        block_position = logical_position / BLOCKSIZE;
        within_block = logical_position % BLOCKSIZE;
        if(block_position >= chain_length) {
            readfile_error(fp, output, "file chain is too short for the requested range");
        }
        physical_index = (size_t) chain[block_position];
        amount = BLOCKSIZE - within_block;
        if(amount > length - copied) {
            amount = length - copied;
        }

        /* Seek to this physical block's requested segment, not to an assumed adjacent block. */
        if((uintmax_t) data_base > (uintmax_t) LONG_MAX ||
           (uintmax_t) physical_index >
               ((uintmax_t) LONG_MAX - (uintmax_t) data_base) /
               (uintmax_t) BLOCKSIZE) {
            readfile_error(fp, output, "file data offset exceeds supported range");
        }
        data_offset = (uintmax_t) data_base +
            (uintmax_t) physical_index * (uintmax_t) BLOCKSIZE;
        if((uintmax_t) within_block >
           (uintmax_t) LONG_MAX - data_offset) {
            readfile_error(fp, output, "file data offset exceeds supported range");
        }
        data_offset += (uintmax_t) within_block;
        if(fseek(fp, (long) data_offset, SEEK_SET) != 0) {
            readfile_error(fp, output, "could not seek to file data");
        }
        if(fread(output + copied, 1, amount, fp) != amount) {
            readfile_error(fp, output, "could not read the complete requested range");
        }
        copied += amount;
    }

    /* Close the read-only filesystem before stdout so close errors produce no data output. */
    if(fclose(fp) != 0) {
        readfile_error(NULL, output, "could not close the simulated file system");
    }

    /* Write exactly the requested number of bytes, preserving embedded zero bytes. */
    if(fwrite(output == NULL ? &empty_output : output, 1, length, stdout) != length) {
        readfile_error(NULL, output, "could not write the complete range to stdout");
    }
    if(fflush(stdout) != 0) {
        readfile_error(NULL, output, "could not flush stdout");
    }

    /* Release the range buffer after the exact output has been flushed. */
    free(output);
}
