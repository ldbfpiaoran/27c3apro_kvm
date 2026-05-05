#!/usr/bin/env node

const fs = require("fs");
const { spawnSync } = require("child_process");

const BLOCK_SIZE_DEFAULT = 4096;

function die(message) {
  console.error(message);
  process.exit(1);
}

function readVarint(buf, state) {
  let shift = 0n;
  let value = 0n;
  while (state.off < buf.length) {
    const b = BigInt(buf[state.off++]);
    value |= (b & 0x7fn) << shift;
    if ((b & 0x80n) === 0n) return Number(value);
    shift += 7n;
  }
  throw new Error("truncated varint");
}

function skipField(buf, state, wireType) {
  if (wireType === 0) {
    readVarint(buf, state);
  } else if (wireType === 1) {
    state.off += 8;
  } else if (wireType === 2) {
    const len = readVarint(buf, state);
    state.off += len;
  } else if (wireType === 5) {
    state.off += 4;
  } else {
    throw new Error(`unsupported wire type ${wireType}`);
  }
  if (state.off > buf.length) throw new Error("field exceeds buffer");
}

function parseMessage(buf, handlers) {
  const state = { off: 0 };
  while (state.off < buf.length) {
    const tag = readVarint(buf, state);
    const field = tag >> 3;
    const wireType = tag & 7;
    const handler = handlers[field];
    if (handler) {
      handler(buf, state, wireType);
    } else {
      skipField(buf, state, wireType);
    }
  }
}

function expectWire(wireType, expected, field) {
  if (wireType !== expected) {
    throw new Error(`field ${field} wire type ${wireType}, expected ${expected}`);
  }
}

function takeLengthDelimited(buf, state, wireType, field) {
  expectWire(wireType, 2, field);
  const len = readVarint(buf, state);
  const out = buf.subarray(state.off, state.off + len);
  state.off += len;
  if (state.off > buf.length) throw new Error(`field ${field} exceeds buffer`);
  return out;
}

function parseExtent(buf) {
  const extent = {};
  parseMessage(buf, {
    1: (b, s, w) => {
      expectWire(w, 0, "Extent.start_block");
      extent.start_block = readVarint(b, s);
    },
    2: (b, s, w) => {
      expectWire(w, 0, "Extent.num_blocks");
      extent.num_blocks = readVarint(b, s);
    },
  });
  return extent;
}

function parseOperation(buf) {
  const op = { dst_extents: [] };
  parseMessage(buf, {
    1: (b, s, w) => {
      expectWire(w, 0, "InstallOperation.type");
      op.type = readVarint(b, s);
    },
    2: (b, s, w) => {
      expectWire(w, 0, "InstallOperation.data_offset");
      op.data_offset = readVarint(b, s);
    },
    3: (b, s, w) => {
      expectWire(w, 0, "InstallOperation.data_length");
      op.data_length = readVarint(b, s);
    },
    6: (b, s, w) => {
      op.dst_extents.push(parseExtent(takeLengthDelimited(b, s, w, "InstallOperation.dst_extents")));
    },
  });
  return op;
}

function parsePartitionInfo(buf) {
  const info = {};
  parseMessage(buf, {
    1: (b, s, w) => {
      expectWire(w, 0, "PartitionInfo.size");
      info.size = readVarint(b, s);
    },
  });
  return info;
}

function parsePartition(buf) {
  const partition = { operations: [] };
  parseMessage(buf, {
    1: (b, s, w) => {
      partition.name = takeLengthDelimited(b, s, w, "PartitionUpdate.partition_name").toString("utf8");
    },
    7: (b, s, w) => {
      partition.new_partition_info = parsePartitionInfo(takeLengthDelimited(b, s, w, "PartitionUpdate.new_partition_info"));
    },
    8: (b, s, w) => {
      partition.operations.push(parseOperation(takeLengthDelimited(b, s, w, "PartitionUpdate.operations")));
    },
    17: (b, s, w) => {
      partition.version = takeLengthDelimited(b, s, w, "PartitionUpdate.version").toString("utf8");
    },
  });
  return partition;
}

function parsePayloadHeader(buf) {
  if (buf.length < 24 || buf.subarray(0, 4).toString("ascii") !== "CrAU") {
    die("payload header is not CrAU");
  }
  return {
    version: Number(buf.readBigUInt64BE(4)),
    manifestSize: Number(buf.readBigUInt64BE(12)),
    metadataSignatureSize: buf.readUInt32BE(20),
  };
}

function parseManifest(buf) {
  const manifest = { block_size: BLOCK_SIZE_DEFAULT, partitions: [] };
  parseMessage(buf, {
    3: (b, s, w) => {
      expectWire(w, 0, "DeltaArchiveManifest.block_size");
      manifest.block_size = readVarint(b, s);
    },
    13: (b, s, w) => {
      manifest.partitions.push(parsePartition(takeLengthDelimited(b, s, w, "DeltaArchiveManifest.partitions")));
    },
  });
  return manifest;
}

function loadMetadata(path) {
  const raw = fs.readFileSync(path);
  const header = parsePayloadHeader(raw.subarray(0, 24));
  const manifest = parseManifest(raw.subarray(24, 24 + header.manifestSize));
  return { header, manifest };
}

function partitionStats(partition, blockSize) {
  const dataOps = partition.operations.filter((op) => (op.data_length || 0) > 0);
  const minDataOffset = Math.min(...dataOps.map((op) => op.data_offset));
  const maxDataEnd = Math.max(...dataOps.map((op) => op.data_offset + op.data_length));
  const dstBytes = Math.max(
    0,
    ...partition.operations.flatMap((op) =>
      op.dst_extents.map((extent) => (extent.start_block + extent.num_blocks) * blockSize)
    )
  );
  return {
    ops: partition.operations.length,
    dataOps: dataOps.length,
    firstDataOffset: minDataOffset,
    dataBytes: maxDataEnd - minDataOffset,
    dstBytes,
    types: [...new Set(partition.operations.map((op) => op.type))].sort((a, b) => a - b),
  };
}

function findTool(names) {
  for (const name of names) {
    const result = spawnSync("sh", ["-c", `command -v "$1"`, "sh", name], { encoding: "utf8" });
    if (result.status === 0) return result.stdout.trim();
  }
  return null;
}

function decompress(type, input) {
  if (type === 0) return input;
  const tool = type === 8 ? findTool(["xz"]) : type === 1 ? findTool(["bzip2"]) : null;
  const args = type === 8 ? ["-dc"] : type === 1 ? ["-dc"] : [];
  if (!tool) die(`unsupported operation type ${type}`);
  const maxBuffer = Math.max(512 * 1024 * 1024, input.length * 16);
  const result = spawnSync(tool, args, { input, maxBuffer });
  if (result.status !== 0) {
    die(`${tool} failed: ${result.stderr.toString("utf8")}`);
  }
  return result.stdout;
}

function writeAt(fd, offset, data) {
  let written = 0;
  while (written < data.length) {
    written += fs.writeSync(fd, data, written, data.length - written, offset + written);
  }
}

function reconstruct(metadataPath, partitionName, dataPath, outPath) {
  const { manifest } = loadMetadata(metadataPath);
  const partition = manifest.partitions.find((p) => p.name === partitionName);
  if (!partition) die(`partition not found: ${partitionName}`);
  const stats = partitionStats(partition, manifest.block_size);
  const data = fs.readFileSync(dataPath);
  const fd = fs.openSync(outPath, "w");
  fs.ftruncateSync(fd, stats.dstBytes);
  try {
    for (const op of partition.operations) {
      if (!op.data_length) continue;
      const srcOffset = op.data_offset - stats.firstDataOffset;
      const chunk = data.subarray(srcOffset, srcOffset + op.data_length);
      const decoded = decompress(op.type, chunk);
      let decodedOffset = 0;
      for (const extent of op.dst_extents) {
        const dstOffset = extent.start_block * manifest.block_size;
        const dstLength = extent.num_blocks * manifest.block_size;
        writeAt(fd, dstOffset, decoded.subarray(decodedOffset, decodedOffset + dstLength));
        decodedOffset += dstLength;
      }
    }
  } finally {
    fs.closeSync(fd);
  }
}

function readExact(fd, offset, length) {
  const out = Buffer.alloc(length);
  let read = 0;
  while (read < length) {
    const n = fs.readSync(fd, out, read, length - read, offset + read);
    if (n <= 0) throw new Error(`short read at offset ${offset + read}`);
    read += n;
  }
  return out;
}

function reconstructFromPayload(metadataPath, partitionName, payloadPath, outPath) {
  const { header, manifest } = loadMetadata(metadataPath);
  const partition = manifest.partitions.find((p) => p.name === partitionName);
  if (!partition) die(`partition not found: ${partitionName}`);
  const stats = partitionStats(partition, manifest.block_size);
  const payloadDataStart = 24 + header.manifestSize + header.metadataSignatureSize;
  const inFd = fs.openSync(payloadPath, "r");
  const outFd = fs.openSync(outPath, "w");
  fs.ftruncateSync(outFd, stats.dstBytes);
  try {
    for (const op of partition.operations) {
      if (!op.data_length) continue;
      const chunk = readExact(inFd, payloadDataStart + op.data_offset, op.data_length);
      const decoded = decompress(op.type, chunk);
      let decodedOffset = 0;
      for (const extent of op.dst_extents) {
        const dstOffset = extent.start_block * manifest.block_size;
        const dstLength = extent.num_blocks * manifest.block_size;
        writeAt(outFd, dstOffset, decoded.subarray(decodedOffset, decodedOffset + dstLength));
        decodedOffset += dstLength;
      }
    }
  } finally {
    fs.closeSync(outFd);
    fs.closeSync(inFd);
  }
}

const [cmd, ...args] = process.argv.slice(2);

if (cmd === "summary") {
  const [metadataPath] = args;
  if (!metadataPath) die("usage: payload_tvconfigs.js summary <payload-metadata.bin>");
  const { header, manifest } = loadMetadata(metadataPath);
  const partitions = manifest.partitions.map((partition) => ({
    name: partition.name,
    ...partitionStats(partition, manifest.block_size),
  }));
  console.log(JSON.stringify({ header, block_size: manifest.block_size, partitions }, null, 2));
} else if (cmd === "range") {
  const [metadataPath, partitionName, payloadStart = "4011"] = args;
  if (!metadataPath || !partitionName) {
    die("usage: payload_tvconfigs.js range <payload-metadata.bin> <partition> [payload-start]");
  }
  const { header, manifest } = loadMetadata(metadataPath);
  const partition = manifest.partitions.find((p) => p.name === partitionName);
  if (!partition) die(`partition not found: ${partitionName}`);
  const stats = partitionStats(partition, manifest.block_size);
  const absoluteStart = Number(payloadStart) + 24 + header.manifestSize + header.metadataSignatureSize + stats.firstDataOffset;
  console.log(JSON.stringify({ absoluteStart, absoluteEnd: absoluteStart + stats.dataBytes - 1, ...stats }, null, 2));
} else if (cmd === "reconstruct") {
  const [metadataPath, partitionName, dataPath, outPath] = args;
  if (!metadataPath || !partitionName || !dataPath || !outPath) {
    die("usage: payload_tvconfigs.js reconstruct <payload-metadata.bin> <partition> <partition-data.bin> <out.img>");
  }
  reconstruct(metadataPath, partitionName, dataPath, outPath);
} else if (cmd === "reconstruct-payload") {
  const [metadataPath, partitionName, payloadPath, outPath] = args;
  if (!metadataPath || !partitionName || !payloadPath || !outPath) {
    die("usage: payload_tvconfigs.js reconstruct-payload <payload-metadata.bin> <partition> <payload.bin> <out.img>");
  }
  reconstructFromPayload(metadataPath, partitionName, payloadPath, outPath);
} else {
  die("usage: payload_tvconfigs.js <summary|range|reconstruct|reconstruct-payload> ...");
}
