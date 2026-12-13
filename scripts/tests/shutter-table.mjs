// SPDX-License-Identifier: MPL-2.0
// Materialize the finite Ephapax policy for native builds without Wasmtime.
import { readFileSync } from 'node:fs';
const unexpectedPrint = () => { throw Error('Unexpected output from shutter policy'); };
const { instance } = await WebAssembly.instantiate(readFileSync(process.argv[2]), {
  env: { print_i32: unexpectedPrint, print_string: unexpectedPrint },
});
for (let state = 0; state < 4; state++) {
  let row = '';
  for (let event = 0; event < 3; event++) {
    const next = instance.exports.transition(state, event);
    if (!Number.isInteger(next) || next < 0 || next > 3) throw Error('Invalid shutter state');
    row += next;
  }
  console.log(row);
}
