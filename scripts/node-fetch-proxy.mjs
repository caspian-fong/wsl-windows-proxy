#!/usr/bin/env node
/**
 * Node.js fetch() proxy wrapper for WSL
 *
 * Node.js built-in fetch() (based on undici) does NOT respect HTTP_PROXY / HTTPS_PROXY
 * env vars in some builds. This wrapper sets the global undici dispatcher to a ProxyAgent,
 * then loads and executes the target script.
 *
 * Usage:
 *   node node-fetch-proxy.mjs /path/to/target-script.mjs [args...]
 *
 * Proxy URL is read from HTTPS_PROXY → HTTP_PROXY env vars, or falls back to
 * a configurable default. Override via env vars.
 */
import { setGlobalDispatcher, ProxyAgent } from '/tmp/node_modules/undici/index.js';

const proxyUrl = process.env.HTTPS_PROXY || process.env.HTTP_PROXY || 'http://WIN_HOST:PORT';
setGlobalDispatcher(new ProxyAgent(proxyUrl));

const scriptPath = process.argv[2];
const scriptArgs = process.argv.slice(3);

process.argv = ['node', scriptPath.split('/').pop(), ...scriptArgs];
const mod = await import('file://' + scriptPath);
if (mod.main) await mod.main();
