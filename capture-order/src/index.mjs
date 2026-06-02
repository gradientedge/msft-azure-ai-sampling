const start = performance.now()
console.log(">>> Index Start (capture-order)")

import { register } from 'node:module';

console.log(">>> Index OTEL hook registering")
register("import-in-the-middle/hook.mjs", import.meta.url)
console.log(">>> Index OTEL hook registered")

console.log(">>> Index OTEL loading")
await import('./opentelemetry.mjs')
console.log(">>> Index OTEL loaded")

console.log(">>> Loading application")
const { handler } = await import('./apps/capture-order.mjs')

export { handler }
console.log(">>> Total time", (performance.now() - start))
console.log(">>> Index End (capture-order)")
