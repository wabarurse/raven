const { getDefaultConfig } = require('expo/metro-config')
const path = require('path')

const projectRoot = __dirname
const monorepoRoot = path.resolve(projectRoot, '..')
const sharedDir = path.resolve(monorepoRoot, 'shared')

const config = getDefaultConfig(projectRoot)

config.watchFolders = [sharedDir]

// Pin shared code's external deps to mobile's own node_modules so files
// outside the mobile/ tree resolve correctly (same pattern as desktop Vite).
const mobileNodeModules = path.resolve(projectRoot, 'node_modules')
config.resolver.extraNodeModules = {
  react: path.resolve(mobileNodeModules, 'react'),
  'react/compiler-runtime': path.resolve(mobileNodeModules, 'react/compiler-runtime.js'),
  'react/jsx-runtime': path.resolve(mobileNodeModules, 'react/jsx-runtime'),
  '@tanstack/react-query': path.resolve(mobileNodeModules, '@tanstack/react-query'),
  expo: path.resolve(mobileNodeModules, 'expo'),
  'expo-document-picker': path.resolve(mobileNodeModules, 'expo-document-picker'),
  'expo-crypto': path.resolve(mobileNodeModules, 'expo-crypto'),
  'expo-file-system': path.resolve(mobileNodeModules, 'expo-file-system'),
  'expo-sharing': path.resolve(mobileNodeModules, 'expo-sharing'),
  'expo-sqlite': path.resolve(mobileNodeModules, 'expo-sqlite'),
  'expo-image-picker': path.resolve(mobileNodeModules, 'expo-image-picker'),
  'expo-router': path.resolve(mobileNodeModules, 'expo-router'),
  'react-native': path.resolve(mobileNodeModules, 'react-native'),
  'react-native-safe-area-context': path.resolve(mobileNodeModules, 'react-native-safe-area-context'),
}

// tsconfig paths map `react` → @types/react for shared-package typechecking, but
// Metro must bundle the runtime package instead.
const reactRuntime = {
  react: path.resolve(mobileNodeModules, 'react/index.js'),
  'react/jsx-runtime': path.resolve(mobileNodeModules, 'react/jsx-runtime.js'),
  'react/jsx-dev-runtime': path.resolve(mobileNodeModules, 'react/jsx-dev-runtime.js'),
  'react/compiler-runtime': path.resolve(mobileNodeModules, 'react/compiler-runtime.js'),
}

const defaultResolveRequest = config.resolver.resolveRequest
config.resolver.resolveRequest = (context, moduleName, platform) => {
  const reactEntry = reactRuntime[moduleName]
  if (reactEntry) {
    return { type: 'sourceFile', filePath: reactEntry }
  }
  if (defaultResolveRequest) {
    return defaultResolveRequest(context, moduleName, platform)
  }
  return context.resolveRequest(context, moduleName, platform)
}

module.exports = config
