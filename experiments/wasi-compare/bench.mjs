// Compare equivalent WASI command modules; retain only checksums and timings.
import {spawnSync} from 'node:child_process';
import {statSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import assert from 'node:assert/strict';

assert.equal(process.argv.length, 4, 'usage: node bench.mjs zig.wasm rust.wasm');
const guests = process.argv.slice(2).map(name => resolve(name));
process.chdir(fileURLToPath(new URL('../..', import.meta.url)));
const median = xs => xs.toSorted((a, b) => a - b)[xs.length >> 1];
const run = (command, args) => {
	const start = process.hrtime.bigint();
	const result = spawnSync(command, args, {encoding: 'utf8', timeout: 120_000});
	const elapsed = Number(process.hrtime.bigint() - start) / 1e6;
	assert.equal(result.status, 0, result.error?.message ?? result.stderr);
	return {output: result.stdout, diagnostics: result.stderr, elapsed};
};
const workloads = [
	['bytes', 0, 8192, 2304],
	['normal', 3, 256, 2304],
	['exponential', 5, 256, 1152],
	['beta', 8, 128, 288],
];
const execute = (guest, args, expected, timed) => {
	const {output, diagnostics, elapsed} = run('wasmtime',
		['run', '-C', 'cache=n', '-C', 'parallel-compilation=n', guest, ...args,
			...(timed ? ['--time'] : [])]);
	assert.equal(output, expected, `${guest}: workload or byte cursor differs`);
	if (!timed) {
		assert.equal(diagnostics, '', `${guest}: unexpected diagnostics`);
		return elapsed;
	}
	assert.match(diagnostics, /^[1-9][0-9]*\n$/, `${guest}: invalid monotonic interval`);
	const ns = Number(diagnostics.trim());
	assert.ok(Number.isSafeInteger(ns));
	return ns / 1e6;
};
const oracle = args => {
	const {output} = run('luajit', ['experiments/bend2_expected.lua', ...args]);
	const {hash, position} = JSON.parse(output);
	assert.ok(Number.isInteger(hash) && /^\d+$/.test(position));
	return output;
};
const time = (args, expected, nsamples, timed) => {
	const times = [[], []];
	for (let sample = 0; sample < nsamples; sample++) {
		for (const idx of sample % 2 === 0 ? [0, 1] : [1, 0]) {
			times[idx].push(execute(guests[idx], args, expected, timed));
		}
	}
	return times;
};
const startupArgs = ['0', '0', '1', '42'];
const startupExpected = oracle(startupArgs);
time(startupArgs, startupExpected, 1, false); // Warm metadata, compilation still uncached.
const startup = time(startupArgs, startupExpected, 15, false);
const results = Object.fromEntries(workloads.map(([label, kind, size, repeats]) => {
	const args = [kind, size, repeats, 42].map(String);
	const expected = oracle(args);
	const elapsed = time(args, expected, 9, true);
	const spread = elapsed.map(samples => ({
		median: median(samples), min: Math.min(...samples), max: Math.max(...samples),
	}));
	const work = size * repeats;
	return [label, {work, elapsedMs: spread, unitsPerSecond: spread.map(s => 1000 * work / s.median)}];
}));
console.log(JSON.stringify({
	runtime: run('wasmtime', ['--version']).output.trim(),
	order: ['zig', 'rust'],
	moduleBytes: guests.map(guest => statSync(guest).size),
	startupMs: startup.map(xs => ({median: median(xs), min: Math.min(...xs), max: Math.max(...xs)})),
	workloads: results,
}, null, 2));
