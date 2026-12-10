#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Read selected fields of an authenticated OTA's AOSP metadata protobuf."""

from pathlib import Path
import re
import sys
from zipfile import BadZipFile, ZipFile


METADATA = 'META-INF/com/android/metadata.pb'
MAX_METADATA_BYTES = 1024 * 1024


def read_varint(data: bytes, offset: int) -> tuple[int, int]:
    value = 0
    for shift in range(0, 64, 7):
        if offset >= len(data):
            break
        byte = data[offset]
        offset += 1
        if shift == 63 and byte > 1:
            break
        value |= (byte & 0x7f) << shift
        if byte < 0x80:
            return value, offset
    raise ValueError('malformed metadata protobuf varint')


def read_fields(data: bytes, selected: set[int]) -> dict[int, list[bytes]]:
    """Read selected length-delimited fields and skip other protobuf fields."""
    fields = {number: [] for number in selected}
    offset = 0
    while offset < len(data):
        tag, offset = read_varint(data, offset)
        number, wire_type = divmod(tag, 8)
        if not 0 < number < 2**29 or (number in selected and wire_type != 2):
            raise ValueError('invalid metadata protobuf field')
        if wire_type == 0:
            _, offset = read_varint(data, offset)
            continue
        if wire_type == 2:
            size, offset = read_varint(data, offset)
        elif wire_type in (1, 5):
            size = 8 if wire_type == 1 else 4
        else:
            raise ValueError('unsupported metadata protobuf wire type')
        end = offset + size
        if end > len(data):
            raise ValueError('truncated metadata protobuf field')
        if number in selected:
            fields[number].append(data[offset:end])
        offset = end
    return fields


def source_sdk(ota: Path, device: str, build: str) -> str:
    with ZipFile(ota) as archive:
        entries = [entry for entry in archive.infolist() if entry.filename == METADATA]
        if len(entries) != 1 or entries[0].file_size > MAX_METADATA_BYTES:
            raise ValueError('expected one bounded META-INF/com/android/metadata.pb entry')
        metadata = archive.read(entries[0])

    # AOSP ota_metadata.proto: OtaMetadata.postcondition = 6; DeviceState
    # device = 1, build_incremental = 3, sdk_level = 5. avbroot 3.39.0
    # prefers this representation over legacy META-INF/com/android/metadata.
    postconditions = read_fields(metadata, {6})[6]
    if len(postconditions) != 1:
        raise ValueError('expected one OTA postcondition')
    fields = read_fields(postconditions[0], {1, 3, 5})
    if fields[1] != [device.encode('ascii')]:
        raise ValueError('OTA postcondition does not match the selected device')
    if fields[3] != [build.encode('ascii')]:
        raise ValueError('OTA postcondition does not match the selected build')
    sdk = fields[5]
    if len(sdk) != 1 or not re.fullmatch(rb'[1-9][0-9]{0,9}', sdk[0]) or int(sdk[0]) > 2**31 - 1:
        raise ValueError('missing or malformed OTA postcondition SDK level')
    return sdk[0].decode('ascii')


if __name__ == '__main__':
    try:
        print(source_sdk(Path(sys.argv[1]), sys.argv[2], sys.argv[3]))
    except (BadZipFile, OSError, RuntimeError, ValueError) as exc:
        sys.exit(f'Error: cannot inspect GrapheneOS source OTA metadata: {exc}')
