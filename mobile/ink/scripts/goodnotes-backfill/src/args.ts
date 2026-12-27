import { parseArgs } from "node:util";
import { DEFAULT_SERVER } from "./server.ts";
import { fail, messageOf, ok } from "./result.ts";
import type { Result } from "./result.ts";

export type Cli = {
  input: string;
  server: string;
  apply: boolean;
  update: boolean;
  overwriteDeviceEdits: boolean;
  strict: boolean;
  plain: boolean;
  converter: string | null;
  log: string | null;
  work: string | null;
  keepWork: boolean;
};

export const HELP = `goodnotes backfill: put a folder of .goodnotes files into raven ink, once.

usage: bun mobile/ink/scripts/goodnotes-backfill/src/main.ts <folder or file> [options]

  default is a DRY RUN: it converts everything, checks the server read-only and writes nothing.
  --apply                     write: create the folders, then upload every new notebook (files first, then the notebook, like the app's sync)
  --server <url>              the private API, default ${DEFAULT_SERVER}
  --update                    replace a notebook that is already on the server but different: new title, folder or files (default: skip it)
  --overwrite-device-edits    with --update: also replace one edited on a device after the Goodnotes file (those edits are lost)
  --strict                    a file with a record the converter does not understand fails (default: the record is left out and reported)
  --converter <path>          the converter (default: mobile/ink/.build/release/ravenink-goodnotes-import, built on first use)
  --log <file>                the log file (default: ./goodnotes-backfill-<time>.log)
  --work <dir>                scratch space for converted packages (default: a temp folder, removed afterwards)
  --keep-work                 do not remove the converted packages
  --plain                     no live progress bars, one line per notebook
  -h, --help

folders: the folder tree under the export's root is created (the folders listed in .goodnotesmeta too, empty ones included) and each notebook goes in its folder.
notebook title = the file name only, e.g. "Problem Set 8" in the folder "math117 / Problems Sets".
the root is the folder that holds .goodnotesmeta (looked for in the folder you gave and its parents); without one, the folder you gave is the first folder.
a notebook's id and a folder's id come from the Goodnotes file / the folder's path, so running it again finds what is there and changes nothing.
exit status: 0 everything fine, 1 any notebook failed or the server could not be read, 2 bad usage.
`;

export const parseCli = (argv: readonly string[]): Result<Cli | "help"> => {
  try {
    const { values, positionals } = parseArgs({
      args: [...argv],
      allowPositionals: true,
      options: {
        apply: { type: "boolean", default: false },
        server: { type: "string", default: DEFAULT_SERVER },
        update: { type: "boolean", default: false },
        "overwrite-device-edits": { type: "boolean", default: false },
        strict: { type: "boolean", default: false },
        converter: { type: "string" },
        log: { type: "string" },
        work: { type: "string" },
        "keep-work": { type: "boolean", default: false },
        plain: { type: "boolean", default: false },
        help: { type: "boolean", short: "h", default: false },
      },
    });
    if (values.help) return ok("help");
    const [input, ...extra] = positionals;
    if (input === undefined) return fail("give the folder (or one .goodnotes file) to read");
    if (extra.length > 0) return fail("one folder only");
    if (values["overwrite-device-edits"] && !values.update) return fail("--overwrite-device-edits only means something with --update");
    if (!/^https?:\/\//.test(values.server)) return fail("--server must be a full address, like http://localhost:8080");
    return ok({
      input,
      server: values.server,
      apply: values.apply,
      update: values.update,
      overwriteDeviceEdits: values["overwrite-device-edits"],
      strict: values.strict,
      plain: values.plain,
      converter: values.converter ?? null,
      log: values.log ?? null,
      work: values.work ?? null,
      keepWork: values["keep-work"],
    });
  } catch (error) {
    return fail(messageOf(error));
  }
};
