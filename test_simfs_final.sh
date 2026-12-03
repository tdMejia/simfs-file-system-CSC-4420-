#!/bin/bash

FS_FILE="test_fs.img"
SIMFS="./simfs"
HEADER_FILE="simfstypes.h"
REF_HEADER="simfstypes.h.ref"   # Optional: instructor's clean simfstypes.h
BACKUP_HEADER="simfstypes.h.orig.bak"

# Colors for output
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

total=0
passed=0

# --- Backup original simfstypes.h and guarantee restore on exit ---
if [ ! -f "$HEADER_FILE" ]; then
    echo -e "${RED}ERROR: $HEADER_FILE not found in $(pwd). Run from starter_code directory.${NC}"
    exit 1
fi
cp "$HEADER_FILE" "$BACKUP_HEADER"

cleanup() {
    if [ -f "$BACKUP_HEADER" ]; then
        mv "$BACKUP_HEADER" "$HEADER_FILE"
        make clean > /dev/null 2>&1 && make > /dev/null 2>&1
    fi
    rm -f tmp_stdout tmp_stderr tmp_bin_in tmp_bin_out tmp_build tmp_header no_such_fs.img "$FS_FILE"
}
trap cleanup EXIT INT TERM

repeat_char() {
    printf '%*s' "$2" '' | tr ' ' "$1"
}

build_with_config() {
    local maxfiles="$1"
    local maxblocks="$2"
    local blocksize="$3"
    local label="$4"

    total=$((total+1))
    echo -e "\n====================================================================="
    echo -e "${YELLOW}BUILD CONFIG: $label (MAXFILES=$maxfiles, MAXBLOCKS=$maxblocks, BLOCKSIZE=$blocksize)${NC}"
    echo -e "====================================================================="
    echo -n "Running: Compile with $label ... "

    # Start from instructor reference header if present, else backed-up header
    local src_header="$BACKUP_HEADER"
    if [ -f "$REF_HEADER" ]; then
        src_header="$REF_HEADER"
    fi

    # Patch #define values portably (works on both GNU and BSD/macOS sed)
    sed -E \
        -e "s/^([[:space:]]*#define[[:space:]]+MAXFILES[[:space:]]+)[0-9]+/\1${maxfiles}/" \
        -e "s/^([[:space:]]*#define[[:space:]]+MAXBLOCKS[[:space:]]+)[0-9]+/\1${maxblocks}/" \
        -e "s/^([[:space:]]*#define[[:space:]]+BLOCKSIZE[[:space:]]+)[0-9]+/\1${blocksize}/" \
        "$src_header" > tmp_header && mv tmp_header "$HEADER_FILE"

    # Verify macros were actually updated
    if ! grep -Eq "^[[:space:]]*#define[[:space:]]+MAXFILES[[:space:]]+${maxfiles}([[:space:]]|$)" "$HEADER_FILE" || \
       ! grep -Eq "^[[:space:]]*#define[[:space:]]+MAXBLOCKS[[:space:]]+${maxblocks}([[:space:]]|$)" "$HEADER_FILE" || \
       ! grep -Eq "^[[:space:]]*#define[[:space:]]+BLOCKSIZE[[:space:]]+${blocksize}([[:space:]]|$)" "$HEADER_FILE"; then
        echo -e "${RED}FAILED${NC} (Could not patch MAXFILES/MAXBLOCKS/BLOCKSIZE in $HEADER_FILE)"
        return 1
    fi

    rm -f "$SIMFS" "$FS_FILE"
    make clean > tmp_build 2>&1 && make >> tmp_build 2>&1
    if [ $? -ne 0 ] || [ ! -x "$SIMFS" ]; then
        echo -e "${RED}FAILED${NC} (Compilation failed)"
        cat tmp_build
        return 1
    fi

    echo -e "${GREEN}PASSED${NC}"
    passed=$((passed+1))
    return 0
}

run_test() {
    local test_name="$1"
    local expected_exit="$2"
    local expected_stdout="$3"
    local cmd_input="$4"  # Data to pipe to stdin (for writefile)
    shift 4
    local cmd=("$@")

    total=$((total+1))
    echo -n "Running: $test_name ... "

    if [ -n "$cmd_input" ]; then
        printf '%s' "$cmd_input" | "${cmd[@]}" > tmp_stdout 2> tmp_stderr
    else
        "${cmd[@]}" < /dev/null > tmp_stdout 2> tmp_stderr
    fi
    local actual_exit=$?
    local actual_stdout=$(cat tmp_stdout)

    if [ "$actual_exit" -ne "$expected_exit" ]; then
        echo -e "${RED}FAILED${NC} (Exit code mismatch)"
        echo "  Command: ${cmd[*]}"
        echo "  Expected Exit Code: $expected_exit, Got: $actual_exit"
        echo "  Stderr output: $(cat tmp_stderr)"
        return 1
    fi

    if [ "$expected_stdout" != "IGNORE" ] && [ "$actual_stdout" != "$expected_stdout" ]; then
        echo -e "${RED}FAILED${NC} (Output mismatch)"
        echo "  Command: ${cmd[*]}"
        echo "  Expected Output length: ${#expected_stdout}, Actual Output length: ${#actual_stdout}"
        return 1
    fi

    echo -e "${GREEN}PASSED${NC}"
    passed=$((passed+1))
    return 0
}

run_zero_check_test() {
    local test_name="$1"
    local sentinel="$2"

    total=$((total+1))
    echo -n "Running: $test_name ... "

    if grep -qa "$sentinel" "$FS_FILE"; then
        echo -e "${RED}FAILED${NC} (Deleted data '$sentinel' still found in $FS_FILE)"
        return 1
    fi

    echo -e "${GREEN}PASSED${NC}"
    passed=$((passed+1))
    return 0
}

run_binary_rw_test() {
    local test_name="$1"
    local target_file="$2"

    total=$((total+1))
    echo -n "Running: $test_name ... "

    printf 'ABC\x00DEF\x00GHI' > tmp_bin_in
    $SIMFS -f $FS_FILE writefile "$target_file" 0 11 < tmp_bin_in > tmp_stdout 2> tmp_stderr
    local w_exit=$?
    if [ "$w_exit" -ne 0 ]; then
        echo -e "${RED}FAILED${NC} (Binary write failed with exit $w_exit)"
        echo "  Stderr output: $(cat tmp_stderr)"
        return 1
    fi

    $SIMFS -f $FS_FILE readfile "$target_file" 0 11 > tmp_bin_out 2> tmp_stderr
    local r_exit=$?
    if [ "$r_exit" -ne 0 ]; then
        echo -e "${RED}FAILED${NC} (Binary read failed with exit $r_exit)"
        echo "  Stderr output: $(cat tmp_stderr)"
        return 1
    fi

    if ! cmp -s tmp_bin_in tmp_bin_out; then
        echo -e "${RED}FAILED${NC} (Binary/NULL-byte payload mismatch)"
        return 1
    fi

    echo -e "${GREEN}PASSED${NC}"
    passed=$((passed+1))
    return 0
}


# #####################################################################
# CONFIG 1: STANDARD (MAXFILES=8, MAXBLOCKS=32, BLOCKSIZE=128)
# Metadata: (16*8)+(4*32) = 256B = 2 blocks | Data: 30 blocks = 3840B
# #####################################################################
if build_with_config 8 32 128 "Standard"; then

    # --- 1) File Name Validation & createfile Basics ---
    echo -e "\n--- 1) File Name Validation & createfile Basics ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1

    run_test "Create valid 10-char file" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "shortname1"
    run_test "Create valid 9-char file" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "shortname"
    run_test "Create minimum 1-char file" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "a"
    run_test "Create exact 11-char max file" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "12345678901"
    run_test "Reject 12-char file (off-by-one >11)" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "123456789012"
    run_test "Reject long file (>11)" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "thisnameistoolong"
    run_test "Reject empty string filename" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile ""
    run_test "Reject duplicate filename" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "shortname1"
    run_test "Create case-sensitive distinct file" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "Shortname1"
    run_test "Create file with punctuation/digits" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "a_b-1.txt"

    # --- 2) MAXFILES Limit & Directory Slot Reuse ---
    echo -e "\n--- 2) MAXFILES Limit & Directory Slot Reuse ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1

    for i in {1..7}; do
        $SIMFS -f $FS_FILE createfile "fill$i" > /dev/null 2>&1
    done

    run_test "Create 8th file (exact MAXFILES)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "fill8"
    run_test "Create 9th file exceeding MAXFILES" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "toomany"
    run_test "Delete first fentry slot (fill1)" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "fill1"
    run_test "Delete middle fentry slot (fill4)" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "fill4"
    run_test "Delete last fentry slot (fill8)" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "fill8"
    run_test "Re-create previously deleted filename (fill1)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "fill1"
    run_test "Reuse freed middle slot (newfile1)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "newfile1"
    run_test "Reuse freed last slot (newfile2)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "newfile2"
    run_test "Reject file after refilling all slots" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "overflow"

    # --- 3) Empty File & Zero-Length Operations ---
    echo -e "\n--- 3) Empty File & Zero-Length Operations ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "emptyf" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "nonempty" > /dev/null 2>&1

    run_test "Zero-length read at offset 0 on empty file" 0 "" "" $SIMFS -f $FS_FILE readfile "emptyf" 0 0
    run_test "Read 1 byte from empty file (fail)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "emptyf" 0 1
    run_test "Zero-length read at offset 1 on empty file (fail)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "emptyf" 1 0
    run_test "Zero-length write at offset 0 on empty file" 0 "IGNORE" "" $SIMFS -f $FS_FILE writefile "emptyf" 0 0
    run_test "Confirm empty file still size 0 after 0-len write" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "emptyf" 0 1
    run_test "Zero-length write at offset 1 on empty file (fail)" 1 "IGNORE" "" $SIMFS -f $FS_FILE writefile "emptyf" 1 0
    run_test "Write initial data to nonempty" 0 "IGNORE" "Hello" $SIMFS -f $FS_FILE writefile "nonempty" 0 5
    run_test "Zero-length write at start of nonempty" 0 "IGNORE" "" $SIMFS -f $FS_FILE writefile "nonempty" 0 0
    run_test "Zero-length write at EOF of nonempty" 0 "IGNORE" "" $SIMFS -f $FS_FILE writefile "nonempty" 5 0
    run_test "Zero-length read at start of nonempty" 0 "" "" $SIMFS -f $FS_FILE readfile "nonempty" 0 0
    run_test "Verify nonempty unchanged after zero-len ops" 0 "Hello" "" $SIMFS -f $FS_FILE readfile "nonempty" 0 5

    # --- 4) Looping Through Multiple Files for Core Read/Write Tests ---
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "shortname1" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "shortname" > /dev/null 2>&1

    for TARGET_FILE in "shortname1" "shortname"; do
        echo -e "\n--- 4) Core Operations on: ${TARGET_FILE} ---"

        run_test "[$TARGET_FILE] Write with offset > file size" 1 "IGNORE" "data" $SIMFS -f $FS_FILE writefile "$TARGET_FILE" 10 4
        run_test "[$TARGET_FILE] Read with offset > file size" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "$TARGET_FILE" 10 4
        run_test "[$TARGET_FILE] Valid write to file" 0 "IGNORE" "Hello, World!" $SIMFS -f $FS_FILE writefile "$TARGET_FILE" 0 13
        run_test "[$TARGET_FILE] Valid read from file" 0 "Hello, World!" "" $SIMFS -f $FS_FILE readfile "$TARGET_FILE" 0 13
        run_test "[$TARGET_FILE] Overwrite middle of file" 0 "IGNORE" "Unix!" $SIMFS -f $FS_FILE writefile "$TARGET_FILE" 7 5
        run_test "[$TARGET_FILE] Verify overwritten file" 0 "Hello, Unix!!" "" $SIMFS -f $FS_FILE readfile "$TARGET_FILE" 0 13
        run_test "[$TARGET_FILE] Atomic write exceeding capacity" 1 "IGNORE" "giant_data_string..." $SIMFS -f $FS_FILE writefile "$TARGET_FILE" 0 99999
    done

    # --- 5) Partial Reads, Partial Overwrites & Appends ---
    echo -e "\n--- 5) Partial Reads, Partial Overwrites & Appends ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "ops" > /dev/null 2>&1

    run_test "Write 10-byte baseline to ops" 0 "IGNORE" "0123456789" $SIMFS -f $FS_FILE writefile "ops" 0 10
    run_test "Read first single byte (0, 1)" 0 "0" "" $SIMFS -f $FS_FILE readfile "ops" 0 1
    run_test "Read last single byte (9, 1)" 0 "9" "" $SIMFS -f $FS_FILE readfile "ops" 9 1
    run_test "Read middle slice (3, 4)" 0 "3456" "" $SIMFS -f $FS_FILE readfile "ops" 3 4
    run_test "Read extending past EOF (8, 5 -> fail)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "ops" 8 5
    run_test "Read starting at exact EOF (10, 1 -> fail)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "ops" 10 1
    run_test "Overwrite beginning without shrinking (0, 3)" 0 "IGNORE" "ABC" $SIMFS -f $FS_FILE writefile "ops" 0 3
    run_test "Verify file size preserved after start overwrite" 0 "ABC3456789" "" $SIMFS -f $FS_FILE readfile "ops" 0 10
    run_test "Append at exact EOF (10, 5)" 0 "IGNORE" "abcde" $SIMFS -f $FS_FILE writefile "ops" 10 5
    run_test "Verify appended file (0, 15)" 0 "ABC3456789abcde" "" $SIMFS -f $FS_FILE readfile "ops" 0 15
    run_test "Combined overwrite + append past EOF (12, 6)" 0 "IGNORE" "XYZ123" $SIMFS -f $FS_FILE writefile "ops" 12 6
    run_test "Verify combined overwrite + append (0, 18)" 0 "ABC3456789abXYZ123" "" $SIMFS -f $FS_FILE readfile "ops" 0 18

    # --- 6) Block Boundary Precision Tests (BLOCKSIZE=128) ---
    echo -e "\n--- 6) Block Boundary Precision Tests (BLOCKSIZE=128) ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "bfile" > /dev/null 2>&1

    P127_A=$(repeat_char 'A' 127)
    P127_B=$(repeat_char 'B' 127)
    P137_M=$(repeat_char 'M' 137)
    P120_A=$(repeat_char 'A' 120)

    run_test "Write BLOCKSIZE-1 (127 bytes)" 0 "IGNORE" "$P127_A" $SIMFS -f $FS_FILE writefile "bfile" 0 127
    run_test "Read back 127 bytes" 0 "$P127_A" "" $SIMFS -f $FS_FILE readfile "bfile" 0 127
    run_test "Append 1 byte to hit exact BLOCKSIZE (128)" 0 "IGNORE" "X" $SIMFS -f $FS_FILE writefile "bfile" 127 1
    run_test "Read exact 1st block (128 bytes)" 0 "${P127_A}X" "" $SIMFS -f $FS_FILE readfile "bfile" 0 128
    run_test "Append 1 byte at exact boundary (128 -> block 2)" 0 "IGNORE" "Y" $SIMFS -f $FS_FILE writefile "bfile" 128 1
    run_test "Read across block 1->2 boundary (126, 3)" 0 "AXY" "" $SIMFS -f $FS_FILE readfile "bfile" 126 3
    run_test "Append 127 bytes to hit exact 2*BLOCKSIZE (256)" 0 "IGNORE" "$P127_B" $SIMFS -f $FS_FILE writefile "bfile" 129 127
    run_test "Read exact 2nd block (128, 128)" 0 "Y${P127_B}" "" $SIMFS -f $FS_FILE readfile "bfile" 128 128
    run_test "Append 1 byte at 256 (allocates block 3)" 0 "IGNORE" "Z" $SIMFS -f $FS_FILE writefile "bfile" 256 1
    run_test "Read across block 2->3 boundary (254, 3)" 0 "BBZ" "" $SIMFS -f $FS_FILE readfile "bfile" 254 3
    run_test "Overwrite spanning blocks 1, 2, and 3 (120, 137)" 0 "IGNORE" "$P137_M" $SIMFS -f $FS_FILE writefile "bfile" 120 137
    run_test "Verify full 257-byte 3-block file" 0 "${P120_A}${P137_M}" "" $SIMFS -f $FS_FILE readfile "bfile" 0 257

    # --- 7) Invalid Arguments, Negative Offsets & Non-Existent Files ---
    echo -e "\n--- 7) Invalid Arguments, Negative Offsets & Non-Existent Files ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "validf" > /dev/null 2>&1
    printf '%s' "hello" | $SIMFS -f $FS_FILE writefile "validf" 0 5 > /dev/null 2>&1

    run_test "Delete non-existent file" 1 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "ghostfile"
    run_test "Read non-existent file" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "ghostfile" 0 5
    run_test "Write non-existent file" 1 "IGNORE" "hello" $SIMFS -f $FS_FILE writefile "ghostfile" 0 5
    run_test "Delete empty string filename (unused fentry trap)" 1 "IGNORE" "" $SIMFS -f $FS_FILE deletefile ""
    run_test "Read empty string filename (unused fentry trap)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "" 0 1
    run_test "Write empty string filename (unused fentry trap)" 1 "IGNORE" "x" $SIMFS -f $FS_FILE writefile "" 0 1
    run_test "Read with negative start offset (-1)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "validf" -1 2
    run_test "Read with negative length (-3)" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "validf" 0 -3
    run_test "Write with negative start offset (-1)" 1 "IGNORE" "ab" $SIMFS -f $FS_FILE writefile "validf" -1 2
    run_test "Write with negative length (-3)" 1 "IGNORE" "abc" $SIMFS -f $FS_FILE writefile "validf" 0 -3
    run_test "Write leaving gap past EOF (start=6, size=5)" 1 "IGNORE" "ab" $SIMFS -f $FS_FILE writefile "validf" 6 2
    run_test "Verify validf intact after all failed ops" 0 "hello" "" $SIMFS -f $FS_FILE readfile "validf" 0 5

    # --- 8) Deletion Edge Cases & Data Zeroing Security ---
    echo -e "\n--- 8) Deletion Edge Cases & Data Zeroing Security ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "empty_del" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "secret" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "multiblk" > /dev/null 2>&1
    printf '%s' "$(repeat_char 'Q' 500)" | $SIMFS -f $FS_FILE writefile "multiblk" 0 500 > /dev/null 2>&1

    SENTINEL="TOPSECRET_SENTINEL_987654"

    run_test "Delete empty 0-byte file (firstblock == -1)" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "empty_del"
    run_test "Double delete already-deleted file" 1 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "empty_del"
    run_test "Delete >11-char filename safely" 1 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "thisnameistoolong"
    run_test "Write secret sentinel to file" 0 "IGNORE" "$SENTINEL" $SIMFS -f $FS_FILE writefile "secret" 0 25
    run_test "Delete secret file" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "secret"
    run_zero_check_test "Verify deleted data zeroed in raw FS image" "$SENTINEL"
    run_test "Delete multi-block file (500 bytes)" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "multiblk"

    # --- 9) Atomicity ("All or Nothing") & Short Stdin ---
    echo -e "\n--- 9) Atomicity (All or Nothing) & Short Stdin ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "filler" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "target" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "empty_t" > /dev/null 2>&1

    FILL_28=$(repeat_char 'F' 3584)
    TARGET_50=$(repeat_char 'A' 50)
    BIG_300=$(repeat_char 'Z' 300)
    BLK_128=$(repeat_char 'E' 128)

    printf '%s' "$FILL_28" | $SIMFS -f $FS_FILE writefile "filler" 0 3584 > /dev/null 2>&1
    printf '%s' "$TARGET_50" | $SIMFS -f $FS_FILE writefile "target" 0 50 > /dev/null 2>&1

    run_test "Atomic failure: write needs 2 new blocks, only 1 free" 1 "IGNORE" "$BIG_300" $SIMFS -f $FS_FILE writefile "target" 20 300
    run_test "Verify target bytes untouched after atomic failure" 0 "$TARGET_50" "" $SIMFS -f $FS_FILE readfile "target" 0 50
    run_test "Verify target size did not grow after atomic failure" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "target" 50 1
    run_test "Verify last free block was not leaked" 0 "IGNORE" "$BLK_128" $SIMFS -f $FS_FILE writefile "empty_t" 0 128
    run_test "Atomic failure on short stdin (5 bytes for len 20)" 1 "IGNORE" "short" $SIMFS -f $FS_FILE writefile "target" 0 20
    run_test "Verify target intact after short-stdin failure" 0 "$TARGET_50" "" $SIMFS -f $FS_FILE readfile "target" 0 50

    # --- 10) Exact Full Disk Capacity & In-Place Overwrite When Full ---
    echo -e "\n--- 10) Exact Full Disk Capacity & In-Place Overwrite When Full ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "maxfile" > /dev/null 2>&1

    PAYLOAD_MAX=$(repeat_char 'X' 3840)
    OVER_200=$(repeat_char 'Y' 200)

    run_test "Write exact full capacity (30 blocks = 3840 bytes)" 0 "IGNORE" "$PAYLOAD_MAX" $SIMFS -f $FS_FILE writefile "maxfile" 0 3840
    run_test "Read back exact 3840-byte file" 0 "$PAYLOAD_MAX" "" $SIMFS -f $FS_FILE readfile "maxfile" 0 3840
    run_test "Reject 1-byte append when disk is 100% full" 1 "IGNORE" "Z" $SIMFS -f $FS_FILE writefile "maxfile" 3840 1
    run_test "In-place overwrite across blocks when 0 blocks free" 0 "IGNORE" "$OVER_200" $SIMFS -f $FS_FILE writefile "maxfile" 120 200
    run_test "Verify in-place overwritten region (118, 204)" 0 "XX${OVER_200}XX" "" $SIMFS -f $FS_FILE readfile "maxfile" 118 204
    run_test "Delete maxfile to free all 30 blocks" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "maxfile"

    $SIMFS -f $FS_FILE createfile "reclaimed" > /dev/null 2>&1
    run_test "Re-allocate all 30 blocks into new file" 0 "IGNORE" "$PAYLOAD_MAX" $SIMFS -f $FS_FILE writefile "reclaimed" 0 3840

    # --- 11A) Fragmentation & Block Reuse Test ---
    echo -e "\n--- 11A) Fragmentation & Block Reuse Test ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for f in fileAA fileA fileB fileC fileD; do
        $SIMFS -f $FS_FILE createfile "$f" > /dev/null 2>&1
    done

    PAYLOAD_A=$(repeat_char 'A' 1500)
    PAYLOAD_B=$(repeat_char 'B' 2000)
    PAYLOAD_C=$(repeat_char 'C' 250)
    PAYLOAD_D=$(repeat_char 'D' 800)

    run_test "Write chunk A (1500B -> 12 blocks)" 0 "IGNORE" "$PAYLOAD_A" $SIMFS -f $FS_FILE writefile "fileA" 0 1500
    run_test "Write chunk B (2000B -> 16 blocks)" 0 "IGNORE" "$PAYLOAD_B" $SIMFS -f $FS_FILE writefile "fileB" 0 2000
    run_test "Write chunk C (250B -> 2 blocks, disk full)" 0 "IGNORE" "$PAYLOAD_C" $SIMFS -f $FS_FILE writefile "fileC" 0 250
    run_test "Verify disk is full (Atomic failure on D)" 1 "IGNORE" "$PAYLOAD_C" $SIMFS -f $FS_FILE writefile "fileD" 0 1000
    run_test "Delete middle file (B) to create hole" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "fileB"
    run_test "Write to D (Reusing B's freed blocks)" 0 "IGNORE" "$PAYLOAD_D" $SIMFS -f $FS_FILE writefile "fileD" 0 800
    run_test "Verify data in reused blocks (fileD)" 0 "$PAYLOAD_D" "" $SIMFS -f $FS_FILE readfile "fileD" 0 800

    # --- 11B) Swiss-Cheese Multi-Hole Stitching ---
    echo -e "\n--- 11B) Swiss-Cheese Multi-Hole Stitching ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1

    P_F1=$(repeat_char '1' 640); P_F2=$(repeat_char '2' 640); P_F3=$(repeat_char '3' 640)
    P_F4=$(repeat_char '4' 640); P_F5=$(repeat_char '5' 640); P_F6=$(repeat_char '6' 640)

    for idx in 1 2 3 4 5 6; do
        $SIMFS -f $FS_FILE createfile "f$idx" > /dev/null 2>&1
    done
    printf '%s' "$P_F1" | $SIMFS -f $FS_FILE writefile "f1" 0 640 > /dev/null 2>&1
    printf '%s' "$P_F2" | $SIMFS -f $FS_FILE writefile "f2" 0 640 > /dev/null 2>&1
    printf '%s' "$P_F3" | $SIMFS -f $FS_FILE writefile "f3" 0 640 > /dev/null 2>&1
    printf '%s' "$P_F4" | $SIMFS -f $FS_FILE writefile "f4" 0 640 > /dev/null 2>&1
    printf '%s' "$P_F5" | $SIMFS -f $FS_FILE writefile "f5" 0 640 > /dev/null 2>&1
    printf '%s' "$P_F6" | $SIMFS -f $FS_FILE writefile "f6" 0 640 > /dev/null 2>&1

    $SIMFS -f $FS_FILE deletefile "f1" > /dev/null 2>&1
    $SIMFS -f $FS_FILE deletefile "f3" > /dev/null 2>&1
    $SIMFS -f $FS_FILE deletefile "f5" > /dev/null 2>&1
    $SIMFS -f $FS_FILE createfile "stitch" > /dev/null 2>&1

    PAYLOAD_STITCH="$(repeat_char 'X' 640)$(repeat_char 'Y' 640)$(repeat_char 'Z' 640)"

    run_test "Write 1920B spanning 3 non-contiguous holes" 0 "IGNORE" "$PAYLOAD_STITCH" $SIMFS -f $FS_FILE writefile "stitch" 0 1920
    run_test "Verify stitched 1920B file readback" 0 "$PAYLOAD_STITCH" "" $SIMFS -f $FS_FILE readfile "stitch" 0 1920
    run_test "Verify surviving file f2 uncorrupted" 0 "$P_F2" "" $SIMFS -f $FS_FILE readfile "f2" 0 640
    run_test "Verify surviving file f4 uncorrupted" 0 "$P_F4" "" $SIMFS -f $FS_FILE readfile "f4" 0 640
    run_test "Verify surviving file f6 uncorrupted" 0 "$P_F6" "" $SIMFS -f $FS_FILE readfile "f6" 0 640
    run_test "Overwrite across stitched hole boundary (635, 10)" 0 "IGNORE" "BOUNDARY!!" $SIMFS -f $FS_FILE writefile "stitch" 635 10
    run_test "Verify cross-hole boundary read (633, 14)" 0 "XXBOUNDARY!!YY" "" $SIMFS -f $FS_FILE readfile "stitch" 633 14

    # --- 11C) Interleaved Non-Contiguous Appends ---
    echo -e "\n--- 11C) Interleaved Non-Contiguous Appends ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for f in ia ib ic; do $SIMFS -f $FS_FILE createfile "$f" > /dev/null 2>&1; done

    A1=$(repeat_char 'a' 128); A2=$(repeat_char 'A' 128); A3=$(repeat_char '1' 128)
    B1=$(repeat_char 'b' 128); B2=$(repeat_char 'B' 128); B3=$(repeat_char '2' 128)
    C1=$(repeat_char 'c' 128); C2=$(repeat_char 'C' 128); C3=$(repeat_char '3' 128)

    printf '%s' "$A1" | $SIMFS -f $FS_FILE writefile "ia" 0 128 > /dev/null 2>&1
    printf '%s' "$B1" | $SIMFS -f $FS_FILE writefile "ib" 0 128 > /dev/null 2>&1
    printf '%s' "$C1" | $SIMFS -f $FS_FILE writefile "ic" 0 128 > /dev/null 2>&1
    printf '%s' "$A2" | $SIMFS -f $FS_FILE writefile "ia" 128 128 > /dev/null 2>&1
    printf '%s' "$B2" | $SIMFS -f $FS_FILE writefile "ib" 128 128 > /dev/null 2>&1
    printf '%s' "$C2" | $SIMFS -f $FS_FILE writefile "ic" 128 128 > /dev/null 2>&1
    printf '%s' "$A3" | $SIMFS -f $FS_FILE writefile "ia" 256 128 > /dev/null 2>&1
    printf '%s' "$B3" | $SIMFS -f $FS_FILE writefile "ib" 256 128 > /dev/null 2>&1
    printf '%s' "$C3" | $SIMFS -f $FS_FILE writefile "ic" 256 128 > /dev/null 2>&1

    IA_SLICE="$(repeat_char 'a' 28)${A2}$(repeat_char '1' 44)"

    run_test "Read full interleaved file ia (384B)" 0 "${A1}${A2}${A3}" "" $SIMFS -f $FS_FILE readfile "ia" 0 384
    run_test "Read full interleaved file ib (384B)" 0 "${B1}${B2}${B3}" "" $SIMFS -f $FS_FILE readfile "ib" 0 384
    run_test "Read full interleaved file ic (384B)" 0 "${C1}${C2}${C3}" "" $SIMFS -f $FS_FILE readfile "ic" 0 384
    run_test "Delete interleaved middle file ib" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "ib"
    run_test "Read cross-block slice of ia after ib deleted" 0 "$IA_SLICE" "" $SIMFS -f $FS_FILE readfile "ia" 100 200

    # --- 12) Special Characters, Binary/NULL I/O, printfs & CLI ---
    echo -e "\n--- 12) Special Characters, Binary/NULL I/O, printfs & CLI ---"
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for f in spec nlfile binf; do $SIMFS -f $FS_FILE createfile "$f" > /dev/null 2>&1; done

    SPECIAL_DATA=$'!@#$%^&*()_+-=[]{}|;:\'",.<>?/ \tend'
    SPECIAL_LEN=${#SPECIAL_DATA}
    NL_DATA=$'line1\nline2\nline3!'
    NL_LEN=${#NL_DATA}

    run_test "Write special characters & tabs" 0 "IGNORE" "$SPECIAL_DATA" $SIMFS -f $FS_FILE writefile "spec" 0 "$SPECIAL_LEN"
    run_test "Read back special characters & tabs" 0 "$SPECIAL_DATA" "" $SIMFS -f $FS_FILE readfile "spec" 0 "$SPECIAL_LEN"
    run_test "Write embedded newlines" 0 "IGNORE" "$NL_DATA" $SIMFS -f $FS_FILE writefile "nlfile" 0 "$NL_LEN"
    run_test "Read back embedded newlines" 0 "$NL_DATA" "" $SIMFS -f $FS_FILE readfile "nlfile" 0 "$NL_LEN"
    run_binary_rw_test "Write & read binary data with embedded NULL bytes" "binf"
    run_test "Run printfs on populated FS" 0 "IGNORE" "" $SIMFS -f $FS_FILE printfs
    run_test "Re-run initfs to overwrite existing FS" 0 "IGNORE" "" $SIMFS -f $FS_FILE initfs
    run_test "Confirm old file wiped after initfs overwrite" 1 "IGNORE" "" $SIMFS -f $FS_FILE readfile "spec" 0 5

    rm -f no_such_fs.img
    run_test "Fail cleanly on non-existent FS image file" 1 "IGNORE" "" $SIMFS -f no_such_fs.img readfile "spec" 0 5
    run_test "Fail cleanly on unknown/invalid command" 1 "IGNORE" "" $SIMFS -f $FS_FILE badcmd
fi


# #####################################################################
# CONFIG 2: SPEC DIAGRAM / NON-ALIGNED METADATA (4, 6, 128)
# Metadata: (16*4)+(4*6) = 88B -> 1 block (40B pad) | Data: 5 blocks = 640B
# #####################################################################
if build_with_config 4 6 128 "Spec Diagram (4/6/128)"; then
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for i in 1 2 3; do $SIMFS -f $FS_FILE createfile "s$i" > /dev/null 2>&1; done

    P640_A=$(repeat_char 'A' 640)
    P640_B=$(repeat_char 'B' 640)

    run_test "[4/6/128] Create 4th file (exact MAXFILES=4)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "s4"
    run_test "[4/6/128] Reject 5th file (>MAXFILES=4)" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "s5"
    run_test "[4/6/128] Write all 5 data blocks (640B)" 0 "IGNORE" "$P640_A" $SIMFS -f $FS_FILE writefile "s1" 0 640
    run_test "[4/6/128] Read back 640B (verifies 40B metadata padding)" 0 "$P640_A" "" $SIMFS -f $FS_FILE readfile "s1" 0 640
    run_test "[4/6/128] Reject 1B write when all 5 data blocks full" 1 "IGNORE" "Z" $SIMFS -f $FS_FILE writefile "s2" 0 1
    run_test "[4/6/128] In-place overwrite across boundary while full" 0 "IGNORE" "0123456789" $SIMFS -f $FS_FILE writefile "s1" 125 10
    run_test "[4/6/128] Verify boundary overwrite slice (123, 14)" 0 "AA0123456789AA" "" $SIMFS -f $FS_FILE readfile "s1" 123 14
    run_test "[4/6/128] Delete s1 to free all 5 data blocks" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "s1"
    run_test "[4/6/128] Write 640B into s2 reusing freed blocks" 0 "IGNORE" "$P640_B" $SIMFS -f $FS_FILE writefile "s2" 0 640
    run_test "[4/6/128] Read back 640B from s2" 0 "$P640_B" "" $SIMFS -f $FS_FILE readfile "s2" 0 640
fi


# #####################################################################
# CONFIG 3: SMALL BLOCKSIZE + MULTI-BLOCK PADDING (6, 20, 64)
# Metadata: (16*6)+(4*20) = 176B -> 3 blocks (16B pad) | Data: 17 blocks = 1088B
# #####################################################################
if build_with_config 6 20 64 "Small Block (6/20/64)"; then
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for i in 1 2 3 4 5; do $SIMFS -f $FS_FILE createfile "c$i" > /dev/null 2>&1; done

    P63_A=$(repeat_char 'A' 63)
    P127_B=$(repeat_char 'B' 127)
    P72_M=$(repeat_char 'M' 72)
    EXP_192="$(repeat_char 'A' 60)${P72_M}$(repeat_char 'B' 60)"
    P896_D=$(repeat_char 'D' 896)
    P192_R=$(repeat_char 'R' 192)

    run_test "[6/20/64] Create 6th file (exact MAXFILES=6)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "c6"
    run_test "[6/20/64] Reject 7th file (>MAXFILES=6)" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "c7"
    run_test "[6/20/64] Write BLOCKSIZE-1 (63 bytes)" 0 "IGNORE" "$P63_A" $SIMFS -f $FS_FILE writefile "c1" 0 63
    run_test "[6/20/64] Append 1B to hit exact BLOCKSIZE (64)" 0 "IGNORE" "X" $SIMFS -f $FS_FILE writefile "c1" 63 1
    run_test "[6/20/64] Append 1B into 2nd block (65)" 0 "IGNORE" "Y" $SIMFS -f $FS_FILE writefile "c1" 64 1
    run_test "[6/20/64] Read across 64B boundary (62, 3)" 0 "AXY" "" $SIMFS -f $FS_FILE readfile "c1" 62 3
    run_test "[6/20/64] Append 127B to reach exact 3 blocks (192B)" 0 "IGNORE" "$P127_B" $SIMFS -f $FS_FILE writefile "c1" 65 127
    run_test "[6/20/64] Overwrite spanning 3 blocks of 64B (60, 72)" 0 "IGNORE" "$P72_M" $SIMFS -f $FS_FILE writefile "c1" 60 72
    run_test "[6/20/64] Verify 192B 3-block file" 0 "$EXP_192" "" $SIMFS -f $FS_FILE readfile "c1" 0 192
    run_test "[6/20/64] Fill remaining 14 blocks (896B -> 17 total)" 0 "IGNORE" "$P896_D" $SIMFS -f $FS_FILE writefile "c2" 0 896
    run_test "[6/20/64] Reject 1B write when all 17 data blocks full" 1 "IGNORE" "Z" $SIMFS -f $FS_FILE writefile "c3" 0 1
    run_test "[6/20/64] Verify 896B readback from c2" 0 "$P896_D" "" $SIMFS -f $FS_FILE readfile "c2" 0 896
    run_test "[6/20/64] Delete c1 to free 3 blocks" 0 "IGNORE" "" $SIMFS -f $FS_FILE deletefile "c1"
    run_test "[6/20/64] Write 192B into c3 reusing 3 freed blocks" 0 "IGNORE" "$P192_R" $SIMFS -f $FS_FILE writefile "c3" 0 192
    run_test "[6/20/64] Read back 192B from c3" 0 "$P192_R" "" $SIMFS -f $FS_FILE readfile "c3" 0 192
fi


# #####################################################################
# CONFIG 4: LARGE BLOCKSIZE & SCALE (16, 64, 256)
# Metadata: (16*16)+(4*64) = 512B = 2 blocks | Data: 62 blocks = 15872B
# #####################################################################
if build_with_config 16 64 256 "Large Scale (16/64/256)"; then
    $SIMFS -f $FS_FILE initfs > /dev/null 2>&1
    for i in {1..15}; do $SIMFS -f $FS_FILE createfile "lg$i" > /dev/null 2>&1; done

    P300="$(repeat_char 'A' 256)$(repeat_char 'B' 44)"
    P10000=$(repeat_char 'C' 10000)
    P5120=$(repeat_char 'D' 5120)

    run_test "[16/64/256] Create 16th file (exact MAXFILES=16)" 0 "IGNORE" "" $SIMFS -f $FS_FILE createfile "lg16"
    run_test "[16/64/256] Reject 17th file (>MAXFILES=16)" 1 "IGNORE" "" $SIMFS -f $FS_FILE createfile "lg17"
    run_test "[16/64/256] Write 300B (>256B block, 2 blocks)" 0 "IGNORE" "$P300" $SIMFS -f $FS_FILE writefile "lg1" 0 300
    run_test "[16/64/256] Read across 256B boundary (250, 12)" 0 "AAAAAABBBBBB" "" $SIMFS -f $FS_FILE readfile "lg1" 250 12
    run_test "[16/64/256] Write 10000B (40 blocks, exceeds default 32)" 0 "IGNORE" "$P10000" $SIMFS -f $FS_FILE writefile "lg2" 0 10000
    run_test "[16/64/256] Read back full 10000B file" 0 "$P10000" "" $SIMFS -f $FS_FILE readfile "lg2" 0 10000
    run_test "[16/64/256] Fill exact remaining 20 blocks (5120B)" 0 "IGNORE" "$P5120" $SIMFS -f $FS_FILE writefile "lg3" 0 5120
    run_test "[16/64/256] Reject 1B write when all 62 data blocks full" 1 "IGNORE" "Z" $SIMFS -f $FS_FILE writefile "lg4" 0 1
    run_test "[16/64/256] Read back 5120B from lg3" 0 "$P5120" "" $SIMFS -f $FS_FILE readfile "lg3" 0 5120
fi


echo -e "\n====================================================================="
echo -e "Testing complete. $passed / $total tests passed."
echo -e "====================================================================="