const { getDefaultConfig } = require('expo/metro-config')
const path = require('path')

const projectRoot = __dirname
const monorepoRoot = path.resolve(projectRoot, '..')
const sharedDir = path.resolve(monorepoRoot, 'shared')

const config = getDefaultConfig(projectRoot)

config.watchFolders = [sharedDir]

// Pin shared code's external deps to mobile's own node_modules so files
// outside the mobile/ tree resolve correctly (same pattern as desktop Vite).
config.resolver.extraNodeModules = {
  react: path.resolve(projectRoot, 'node_modules/react'),
  'react/compiler-runtime': path.resolve(projectRoot, 'node_modules/react/compiler-runtime.js'),
  'react/jsx-runtime': path.resolve(projectRoot, 'node_modules/react/jsx-runtime'),
  '@tanstack/react-query': path.resolve(projectRoot, 'node_modules/@tanstack/react-query'),
}

module.exports = config
