import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// Repacks InternalModuleRegistryConstants.bin to strip JS source text of removed features
// while preserving Header.sourceStamp, Header.engineStamp, moduleCount, dep tables, names, and urls.
export function repackBuiltins(
  buildDir: string,
  outDir: string,
  removedFeatures: ReadonlySet<string>,
  clangPath: string,
  arch: "arm64" | "x86_64",
  arm64Cpu?: string,
): { object: string; beforeBytes: number; afterBytes: number; strippedCount: number; keptCount: number } {
  const codegen = join(buildDir, "codegen");
  const binPath = join(codegen, "InternalModuleRegistryConstants.bin");
  const hdrPath = join(codegen, "InternalModuleRegistryConstants.h");
  const bin = readFileSync(binPath);
  const hdr = readFileSync(hdrPath, "utf8");

  if (bin.toString("latin1", 0, 8) !== "BUNBLTNS") {
    throw new Error("unexpected InternalModuleRegistryConstants.bin magic");
  }
  const version = bin.readUInt32LE(8);
  const sourceStamp = bin.readUInt32LE(12);
  const moduleCount = bin.readUInt32LE(16);
  const modulesOffset = bin.readUInt32LE(20);
  const depOffsetsOffset = bin.readUInt32LE(24);
  const depsOffset = bin.readUInt32LE(28);
  const dataOffset = bin.readUInt32LE(32);
  const dataLength = bin.readUInt32LE(36);
  const engineStamp = bin.readUInt32LE(40);
  const reserved = bin.readUInt32LE(44);

  const featuresMatch = hdr.match(/moduleFeatures\[\d+\]\s*=\s*\{([\s\S]*?)\};/);
  if (!featuresMatch) throw new Error("could not find moduleFeatures in InternalModuleRegistryConstants.h");
  const features = featuresMatch[1]
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean)
    .map((s) => (s.startsWith("Bun::Feature::") ? s.slice("Bun::Feature::".length) : null));

  const oldData = bin.subarray(dataOffset, dataOffset + dataLength);
  // chunks[0] is functionsSource + "\0"
  const fnEnd = oldData.indexOf(0);
  if (fnEnd < 0) throw new Error("unterminated functionsSource in InternalModuleRegistryConstants.bin");
  const chunks: Buffer[] = [oldData.subarray(0, fnEnd + 1)];
  let cursor = chunks[0].length;
  const push = (buf: Buffer) => {
    const off = cursor;
    chunks.push(buf);
    cursor += buf.length;
    return off;
  };
  const stubSource = Buffer.from('(function (){"use strict";return {}})\n\0', "latin1");
  const stubOff = push(stubSource);
  const stubLen = stubSource.length - 1;

  const newRecords = Buffer.alloc(moduleCount * 24);
  let strippedCount = 0;
  let keptCount = 0;
  let strippedSourceBytes = 0;
  let keptSourceBytes = 0;

  for (let i = 0; i < moduleCount; i++) {
    const recOff = modulesOffset + i * 24;
    const nameOff = bin.readUInt32LE(recOff);
    const nameLen = bin.readUInt32LE(recOff + 4);
    const urlOff = bin.readUInt32LE(recOff + 8);
    const urlLen = bin.readUInt32LE(recOff + 12);
    const codeOff = bin.readUInt32LE(recOff + 16);
    const codeLen = bin.readUInt32LE(recOff + 20);

    const newNameOff = push(oldData.subarray(nameOff, nameOff + nameLen + 1));
    const newUrlOff = push(oldData.subarray(urlOff, urlOff + urlLen + 1));
    const name = oldData.subarray(nameOff, nameOff + nameLen).toString("latin1");
    const feat = features[i] ?? null;
    const isUnusedNodeOrInternal =
      name.startsWith("internal:repl/") ||
      name.startsWith("internal:quic/") ||
      name.startsWith("internal:sql/") ||
      name.startsWith("internal:test") ||
      name.startsWith("internal:debugger") ||
      name.startsWith("internal:inspector/") ||
      name.startsWith("internal:readline/") ||
      name.startsWith("internal:fs/") ||
      name.startsWith("internal:http") ||
      name.startsWith("internal:net") ||
      name.startsWith("internal:tls") ||
      name.startsWith("internal:dns") ||
      name.startsWith("internal:dgram") ||
      name.startsWith("internal:cluster") ||
      name.startsWith("internal:child_process") ||
      name.startsWith("internal:v8") ||
      name.startsWith("internal:vm") ||
      name.startsWith("internal:zlib") ||
      name === "internal:trace_events" ||
      name === "ws" ||
      name === "undici" ||
      (name.startsWith("node:") &&
        name !== "node:buffer" &&
        name !== "node:async_hooks");
    let newCodeOff: number;
    let newCodeLen: number;
    if ((feat && removedFeatures.has(feat)) || isUnusedNodeOrInternal) {
      newCodeOff = stubOff;
      newCodeLen = stubLen;
      strippedCount++;
      strippedSourceBytes += codeLen;
    } else {
      newCodeOff = push(oldData.subarray(codeOff, codeOff + codeLen + 1));
      newCodeLen = codeLen;
      keptCount++;
      keptSourceBytes += codeLen;
    }
    const dst = i * 24;
    newRecords.writeUInt32LE(newNameOff, dst);
    newRecords.writeUInt32LE(nameLen, dst + 4);
    newRecords.writeUInt32LE(newUrlOff, dst + 8);
    newRecords.writeUInt32LE(urlLen, dst + 12);
    newRecords.writeUInt32LE(newCodeOff, dst + 16);
    newRecords.writeUInt32LE(newCodeLen, dst + 20);
  }

  const newData = Buffer.concat(chunks);
  const outBlob = Buffer.alloc(dataOffset + newData.length);
  // Copy header + dep tables verbatim, then overwrite dataLength and records
  bin.copy(outBlob, 0, 0, dataOffset);
  outBlob.writeUInt32LE(version, 8);
  outBlob.writeUInt32LE(sourceStamp, 12);
  outBlob.writeUInt32LE(moduleCount, 16);
  outBlob.writeUInt32LE(modulesOffset, 20);
  outBlob.writeUInt32LE(depOffsetsOffset, 24);
  outBlob.writeUInt32LE(depsOffset, 28);
  outBlob.writeUInt32LE(dataOffset, 32);
  outBlob.writeUInt32LE(newData.length, 36);
  outBlob.writeUInt32LE(engineStamp, 40);
  outBlob.writeUInt32LE(reserved, 44);
  newRecords.copy(outBlob, modulesOffset);
  newData.copy(outBlob, dataOffset);

  const slimBin = join(outDir, "InternalModuleRegistryConstants-slim.bin");
  const slimAsm = join(outDir, "InternalModuleRegistryConstants-slim.S");
  const slimObj = join(outDir, "InternalModuleRegistryConstants-slim.o");
  writeFileSync(slimBin, outBlob);
  writeFileSync(
    slimAsm,
    `.section __TEXT,__bun_builtins,regular,no_dead_strip
.globl _bun_internal_modules_header
.globl _bun_internal_modules_data
.p2align 4
_bun_internal_modules_header:
.incbin ${JSON.stringify(slimBin)}, 0, ${dataOffset}
_bun_internal_modules_data:
.incbin ${JSON.stringify(slimBin)}, ${dataOffset}
`,
  );
  const cpuFlags = arch === "arm64" && arm64Cpu ? ["-mcpu=" + arm64Cpu] : [];
  execFileSync(clangPath, [
    "-c",
    "-target",
    arch + "-apple-macos13.0",
    ...cpuFlags,
    slimAsm,
    "-o",
    slimObj,
  ], { stdio: "inherit" });

  console.log(
    `[repack-builtins] ${bin.length} -> ${outBlob.length} bytes (-${bin.length - outBlob.length} B): stripped ${strippedCount} modules (${strippedSourceBytes} B), kept ${keptCount} modules (${keptSourceBytes} B), functionsSource=${fnEnd} B`,
  );
  return {
    object: slimObj,
    beforeBytes: bin.length,
    afterBytes: outBlob.length,
    strippedCount,
    keptCount,
  };
}
