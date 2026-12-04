import { existsSync, readFileSync } from "node:fs";
import { join, posix } from "node:path";

export function keepBuiltinDependencies(
  bunRoot: string,
  codegen: string,
  removed: Set<string>,
) {
  const modules = readFileSync(join(codegen, "builtins.manifest"), "utf8")
    .split("\n")
    .filter((line) => line.startsWith("module\t"))
    .map((line) => {
      const [, id, file, name] = line.split("\t");
      return { id: Number(id), file, name };
    });
  const registry = readFileSync(join(codegen, "InternalModuleRegistryConstants.bin"));
  if (registry.toString("latin1", 0, 8) !== "BUNBLTNS" || registry.readUInt32LE(8) !== 2) {
    throw new Error("unexpected builtin registry format");
  }
  const jsCount = registry.readUInt32LE(16);
  const moduleUses = new Map<string, string[]>();
  const { entries } = JSON.parse(readFileSync(join(codegen, "builtin-uses.json"), "utf8"));
  for (const { path, kind, uses } of entries) {
    if (kind === "Module" || kind === "InternalModule") {
      moduleUses.set(path, uses.filter((use: { isConditional: boolean }) => !use.isConditional)
        .map((use: { feature: string }) => use.feature));
    }
  }

  const byName = new Map(modules.map((module) => [module.name, module]));
  const byFile = new Map(modules.filter((module) => module.file !== "-")
    .map((module) => [module.file, module]));
  const root = join(bunRoot, "src/js");
  const transpiler = new Bun.Transpiler({ loader: "tsx" });
  const reachable = new Set(modules.filter(({ id, name }) =>
    id < jsCount && name !== "-" && !name.startsWith("internal:") &&
    !moduleUses.get(name)?.some((feature) => removed.has(feature)),
  ));
  const kept = new Set<string>();
  for (const module of reachable) {
    if (module.id >= jsCount) continue;
    const aot = join(root, "ahead-of-time", module.file);
    const source = readFileSync(existsSync(aot) ? aot : join(root, module.file), "utf8");
    for (const { kind, path } of transpiler.scanImports(source)) {
      if (kind === "require-resolve") continue;
      const relative = posix.join(posix.dirname(module.file), path);
      const dependency = byName.get(path) ?? byName.get("node:" + path) ??
        [relative, path].flatMap((file) => [file, file + ".ts", file + ".js"])
          .map((file) => byFile.get(file)).find(Boolean);
      if (!dependency) continue;
      for (const feature of moduleUses.get(dependency.name) ?? []) {
        if (removed.has(feature)) kept.add(feature);
      }
      reachable.add(dependency);
    }
  }
  for (const feature of kept) removed.delete(feature);
  if (kept.size) console.log(`keeping builtin dependencies: ${[...kept].sort().join(", ")}`);
}
