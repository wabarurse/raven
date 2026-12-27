import { existsSync } from "node:fs";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { HELP, parseCli } from "./args.ts";
import type { Cli } from "./args.ts";
import { fanOut } from "./events.ts";
import { createLogReporter } from "./log.ts";
import { run } from "./run.ts";
import { createScreenReporter } from "./ui.ts";

const here = dirname(fileURLToPath(import.meta.url));
const inkPackage = resolve(here, "..", "..", "..");

const stamp = (): string => new Date().toISOString().replace(/[:T]/g, "-").slice(0, 19);

const ensureConverter = async (cli: Cli): Promise<string | null> => {
  if (cli.converter !== null) return resolve(cli.converter);
  const built = join(inkPackage, ".build", "release", "ravenink-goodnotes-import");
  process.stderr.write("building the converter (swift, release) ...\n");
  const build = Bun.spawn(["swift", "build", "-c", "release", "--product", "ravenink-goodnotes-import", "--package-path", inkPackage], {
    stdout: "ignore",
    stderr: "inherit",
  });
  if ((await build.exited) !== 0 || !existsSync(built)) return null;
  return built;
};

const main = async (): Promise<number> => {
  const cli = parseCli(Bun.argv.slice(2));
  if (!cli.ok) {
    process.stderr.write(`${cli.error}\n\n${HELP}`);
    return 2;
  }
  if (cli.data === "help") {
    process.stdout.write(HELP);
    return 0;
  }
  const options = cli.data;
  const converter = await ensureConverter(options);
  if (converter === null) {
    process.stderr.write("could not build the converter; run `swift build -c release --product ravenink-goodnotes-import` in mobile/ink to see why\n");
    return 2;
  }
  const logPath = resolve(options.log ?? `goodnotes-backfill-${stamp()}.log`);
  const workRoot = options.work !== null ? resolve(options.work) : await mkdtemp(join(tmpdir(), "goodnotes-backfill-"));
  const isTty = process.stdout.isTTY;
  const noColor = process.env.NO_COLOR !== undefined;
  const screen = createScreenReporter({
    write: (text) => process.stdout.write(text),
    columns: () => (Number.isFinite(process.stdout.columns) ? process.stdout.columns : 100),
    live: isTty && !options.plain,
    color: isTty && !noColor,
  });
  const log = createLogReporter(logPath);
  const reporter = fanOut([screen, log]);
  const interrupted = (): void => {
    process.stdout.write("\ninterrupted: nothing half-written is left on the server (a notebook is recorded only after its files are up). run it again any time.\n");
    void rm(workRoot, { recursive: true, force: true }).finally(() => process.exit(130));
  };
  process.on("SIGINT", interrupted);

  const result = await run(
    {
      input: options.input,
      server: options.server,
      apply: options.apply,
      update: options.update,
      overwriteDeviceEdits: options.overwriteDeviceEdits,
      strict: options.strict,
      converter,
      workRoot,
      keepWork: options.keepWork,
      logPath,
      leftOutDirectory: `${logPath.replace(/\.log$/, "")}.left-out`,
    },
    reporter,
  );
  if (options.work === null && !options.keepWork) await rm(workRoot, { recursive: true, force: true });
  if (!result.ok) {
    log.notice(`stopped before converting: ${result.error}`);
    process.stderr.write(`error: ${result.error}\n`);
    return 1;
  }
  return result.data.exitCode;
};

process.exitCode = await main();
