#!/usr/bin/env python3
import struct
import sys

FILE_IDENTIFIER = 0x1BEEF11E

TLV_INT = {0x00: 1, 0x01: 2, 0x02: 4, 0x03: 8}
TLV_UINT = {0x04: 1, 0x05: 2, 0x06: 4, 0x07: 8}
TLV_UTF8 = {0x0C: 1, 0x0D: 2, 0x0E: 4, 0x0F: 8}
TLV_BYTES = {0x10: 1, 0x11: 2, 0x12: 4, 0x13: 8}
TLV_END = 0x18
TLV_STRUCT = 0x15
TAG_FORM_ANONYMOUS = 0
TAG_FORM_CONTEXT = 1

TAG_VENDOR_ID = 0
TAG_PRODUCT_ID = 1
TAG_VERSION = 2
TAG_VERSION_STRING = 3


def read_length(data, pos, size):
    return int.from_bytes(data[pos:pos + size], "little"), pos + size


def parse_header_struct(data):
    fields = {}
    pos = 0
    control = data[pos]
    pos += 1
    if control & 0x1F != TLV_STRUCT or control >> 5 != TAG_FORM_ANONYMOUS:
        raise ValueError("header does not start with an anonymous TLV structure")
    while True:
        control = data[pos]
        pos += 1
        if control == TLV_END:
            return fields
        element = control & 0x1F
        if control >> 5 != TAG_FORM_CONTEXT:
            raise ValueError("unexpected tag form %d in the header" % (control >> 5))
        tag = data[pos]
        pos += 1
        if element in TLV_UINT:
            size = TLV_UINT[element]
            fields[tag] = int.from_bytes(data[pos:pos + size], "little")
            pos += size
        elif element in TLV_INT:
            size = TLV_INT[element]
            fields[tag] = int.from_bytes(data[pos:pos + size], "little", signed=True)
            pos += size
        elif element in TLV_UTF8:
            length, pos = read_length(data, pos, TLV_UTF8[element])
            fields[tag] = data[pos:pos + length].decode("utf-8")
            pos += length
        elif element in TLV_BYTES:
            length, pos = read_length(data, pos, TLV_BYTES[element])
            fields[tag] = data[pos:pos + length]
            pos += length
        else:
            raise ValueError("unsupported TLV element type 0x%02x" % element)


def parse(path):
    with open(path, "rb") as handle:
        identifier, total_size, header_size = struct.unpack("<IQI", handle.read(16))
        if identifier != FILE_IDENTIFIER:
            raise ValueError("not a Matter OTA image: identifier 0x%08x" % identifier)
        header = parse_header_struct(handle.read(header_size))
    return {
        "total_size": total_size,
        "vendor_id": header[TAG_VENDOR_ID],
        "product_id": header[TAG_PRODUCT_ID],
        "version": header[TAG_VERSION],
        "version_string": header[TAG_VERSION_STRING],
    }


def main():
    path, vendor, product, version, version_string = sys.argv[1:6]
    actual = parse(path)
    expected = {
        "vendor_id": int(vendor, 0),
        "product_id": int(product, 0),
        "version": int(version, 0),
        "version_string": version_string,
    }
    print("ota header: vendor=0x%04X product=0x%04X version=%d version_string=%r total_size=%d" % (
        actual["vendor_id"], actual["product_id"], actual["version"], actual["version_string"], actual["total_size"]))
    mismatches = [key for key, value in expected.items() if actual[key] != value]
    if mismatches:
        print("ota header mismatch: %s" % ", ".join("%s expected %r got %r" % (k, expected[k], actual[k]) for k in mismatches))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
