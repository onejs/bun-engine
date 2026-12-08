import { existsSync, readFileSync } from "node:fs";
import { join, posix } from "node:path";

type BuiltinUse = {
  path: string;
  kind: string;
  uses: { feature: string; isConditional: boolean }[];
};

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
  const { entries }: { entries: BuiltinUse[] } = JSON.parse(
    readFileSync(join(codegen, "builtin-uses.json"), "utf8"),
  );
  for (const { path, kind, uses } of entries) {
    if (kind === "Module" || kind === "InternalModule") {
      moduleUses.set(path, uses.filter((use) => !use.isConditional).map((use) => use.feature));
    }
  }

  const byName = new Map(modules.map((module) => [module.name, module]));
  const byFile = new Map(modules.filter((module) => module.file !== "-")
    .map((module) => [module.file, module]));
  const findFile = (file: string) =>
    byFile.get(file) ?? byFile.get(file + ".ts") ?? byFile.get(file + ".js");
  const root = join(bunRoot, "src/js");
  const transpiler = new Bun.Transpiler({ loader: "tsx" });
  const isStrippedByRepack = (name: string) =>
    name.startsWith("internal:") ||
    name.startsWith("internal/") ||
    name === "ws" ||
    name === "undici" ||
    name === "bun:bake" ||
    (name.startsWith("node:") &&
      name !== "node:buffer" &&
      name !== "node:async_hooks");
  const publicModules = modules.filter(({ id, name }) =>
    id < jsCount && name !== "-" && !isStrippedByRepack(name),
  );
  const reachable = new Set<(typeof modules)[number]>();
  const includeEnabledModules = () => {
    for (const module of publicModules) {
      if (!moduleUses.get(module.name)?.some((feature) => removed.has(feature))) reachable.add(module);
    }
  };
  includeEnabledModules();
  const kept: string[] = [];
  for (const module of reachable) {
    if (module.id >= jsCount) continue;
    const aot = join(root, "ahead-of-time", module.file);
    const source = readFileSync(existsSync(aot) ? aot : join(root, module.file), "utf8");
    for (const { kind, path } of transpiler.scanImports(source)) {
      if (kind === "require-resolve") continue;
      const relative = posix.join(posix.dirname(module.file), path);
      const dependency = byName.get(path) ?? byName.get("node:" + path) ??
        findFile(relative) ?? findFile(path);
      if (!dependency) continue;
      for (const feature of moduleUses.get(dependency.name) ?? []) {
        if (removed.delete(feature)) {
          kept.push(feature);
          includeEnabledModules();
        }
      }
      reachable.add(dependency);
    }
  }
  if (kept.length) console.log(`keeping builtin dependencies: ${kept.sort().join(", ")}`);
}
