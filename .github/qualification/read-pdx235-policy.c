/* Qualification only: read-only policy.conf export, not a policy patcher. */
#include <stdio.h>
#include <stdlib.h>
#include <sepol/policydb/policydb.h>
#include <sepol/kernel_to_conf.h>

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    FILE *input = fopen(argv[1], "rb");
    if (!input) return 1;
    if (fseek(input, 0, SEEK_END) != 0) return 1;
    long size = ftell(input);
    if (size <= 0 || fseek(input, 0, SEEK_SET) != 0) return 1;
    void *bytes = malloc((size_t)size);
    if (!bytes || fread(bytes, 1, (size_t)size, input) != (size_t)size) return 1;
    if (fclose(input) != 0) return 1;
    policydb_t policy;
    if (policydb_init(&policy) < 0) return 1;
    if (policydb_from_image(NULL, bytes, (size_t)size, &policy) < 0) {
        fputs("Android libsepol could not parse compiled policy\n", stderr);
        return 1;
    }
    free(bytes);
    FILE *out = fopen(argv[2], "w");
    if (!out) return 1;
    int result = sepol_kernel_policydb_to_conf(out, &policy);
    int close_result = fclose(out);
    policydb_destroy(&policy);
    if (result != 0 || close_result != 0) {
        fputs("Android libsepol could not export compiled policy\n", stderr);
        return 1;
    }
    return 0;
}
