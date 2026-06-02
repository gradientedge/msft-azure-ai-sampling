import esbuild from 'esbuild'
import fs from 'node:fs'

const appDir = process.cwd()
const packageDir = appDir
const packageJson = JSON.parse(fs.readFileSync(`${packageDir}/package.json`, 'utf8'))

const outPackageDir = `${packageDir}/dist`
const outDir = `${outPackageDir}/dist/src`

function createExternalPackages() {
  const externalPackagesBeforeResolution = [
    '@azure/functions-opentelemetry-instrumentation',
    '@azure/monitor-opentelemetry-exporter',
    '@opentelemetry/instrumentation-dns',
    '@opentelemetry/core',
    '@opentelemetry/api',
    '@opentelemetry/resource-detector-azure',
    '@opentelemetry/resources',
    '@opentelemetry/instrumentation',
    '@opentelemetry/instrumentation-undici',
    '@opentelemetry/instrumentation-runtime-node',
    '@opentelemetry/instrumentation-net',
    '@opentelemetry/instrumentation-http',
    '@opentelemetry/instrumentation-fs',
    '@opentelemetry/sdk-logs',
    '@opentelemetry/sdk-trace-node',
    '@opentelemetry/sdk-metrics',
    'semver',
    'shimmer',
    'import-in-the-middle',
    '@azure/functions',
    '@azure/service-bus',
  ]
  const resolvedPackages = new Set()
  const findPackageJson = pkg => {
    const direct = `node_modules/${pkg}/package.json`
    if (fs.existsSync(direct)) return direct
    // Walk every nested node_modules directory and look for the package there.
    const walk = dir => {
      let entries
      try { entries = fs.readdirSync(dir, { withFileTypes: true }) } catch { return null }
      for (const entry of entries) {
        if (!entry.isDirectory()) continue
        const full = `${dir}/${entry.name}`
        if (entry.name === 'node_modules') {
          const candidate = `${full}/${pkg}/package.json`
          if (fs.existsSync(candidate)) return candidate
        }
        const hit = walk(full)
        if (hit) return hit
      }
      return null
    }
    return walk('node_modules')
  }
  const visited = new Set()
  const resolvePackage = pkg => {
    if (visited.has(pkg)) return
    visited.add(pkg)
    const pjPath = findPackageJson(pkg)
    if (!pjPath) {
      console.warn(`Skipping ${pkg}: not found in node_modules tree`)
      return
    }
    const packageJson = JSON.parse(fs.readFileSync(pjPath, 'utf8'))
    // Only add to copy/external list if it's hoisted to top-level node_modules
    if (fs.existsSync(`node_modules/${pkg}/package.json`)) {
      resolvedPackages.add(pkg)
    }
    if (packageJson.dependencies) {
      Object.keys(packageJson.dependencies).forEach(dep => {
        if (!visited.has(dep)) resolvePackage(dep)
      })
    }
  }
  externalPackagesBeforeResolution.forEach(resolvePackage)
  return Array.from(resolvedPackages)
}

const externalPackages = createExternalPackages()

const bannerJs = [
  'const __filename=(await import("node:url")).fileURLToPath(import.meta.url);',
  'import { createRequire as topLevelCreateRequire } from "module";',
  'const require = topLevelCreateRequire(import.meta.url);',
].join('')

const common = {
  bundle: true,
  sourcemap: true,
  sourcesContent: true,
  minify: false,
  keepNames: true,
  platform: 'node',
  target: 'node22',
  format: 'esm',
  banner: { js: bannerJs },
  external: ['@azure/functions-core', ...externalPackages],
}

await Promise.all([
  esbuild.build({
    ...common,
    entryPoints: [`${packageDir}/src/opentelemetry.ts`],
    outfile: `${outDir}/opentelemetry.mjs`,
  }),
  esbuild.build({
    ...common,
    entryPoints: [`${packageDir}/src/apps/capture-order.ts`],
    outfile: `${outDir}/apps/capture-order.mjs`,
  }),
])

if (fs.existsSync(`${packageDir}/host.json`)) {
  fs.cpSync(`${packageDir}/host.json`, `${outPackageDir}/host.json`, { force: true, preserveTimestamps: true })
  fs.writeFileSync(`${outPackageDir}/package.json`, JSON.stringify({
    name: packageJson.name,
    version: packageJson.version,
    type: 'module',
    main: 'dist/src/apps/capture-order.mjs',
  }), { flag: 'w+' })
}

externalPackages.forEach(pkg => {
  const src = `node_modules/${pkg}`
  const dest = `${outPackageDir}/node_modules/${pkg}`
  fs.cpSync(src, dest, { recursive: true })
})

console.log('Code packaging completed for capture-order')
