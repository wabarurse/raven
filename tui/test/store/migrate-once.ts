import { migrate } from "../../src/store/migrate";

const [legacyDir, base] = process.argv.slice(2);
if (legacyDir === undefined || base === undefined) {
  process.exit(2);
}
const r = migrate(legacyDir, base);
process.stdout.write(r.ok ? r.data.t : r.error.t);
