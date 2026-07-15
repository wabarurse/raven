import { defineConfig, externalizeDepsPlugin } from 'electron-vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { resolve } from 'path'

export default defineConfig({
  main: {
    plugins: [externalizeDepsPlugin()],
  },
  preload: {
    plugins: [externalizeDepsPlugin()],
  },
  renderer: {
    envDir: resolve(__dirname),
    plugins: [tailwindcss(), react()],
    resolve: {
      alias: {
        '@': resolve(__dirname, 'src/renderer/src'),
        '@notes-engine': resolve(__dirname, '../shared/notesEngine/src'),
        '@hnote-engine': resolve(__dirname, '../shared/hnoteEngine/src'),
        '@graph': resolve(__dirname, '../shared/graph/src'),
        // Pin shared code's external deps to desktop's own node_modules so that
        // files outside the desktop/ tree resolve correctly.
        'react': resolve(__dirname, 'node_modules/react'),
        'react/jsx-runtime': resolve(__dirname, 'node_modules/react/jsx-runtime'),
        'react-dom': resolve(__dirname, 'node_modules/react-dom'),
        'react-force-graph-2d': resolve(__dirname, 'node_modules/react-force-graph-2d'),
        '@tanstack/react-query': resolve(__dirname, 'node_modules/@tanstack/react-query'),
        'strata-editor': resolve(__dirname, 'node_modules/strata-editor'),
        '@codemirror/autocomplete': resolve(__dirname, 'node_modules/@codemirror/autocomplete'),
        '@codemirror/commands': resolve(__dirname, 'node_modules/@codemirror/commands'),
        '@codemirror/lang-markdown': resolve(__dirname, 'node_modules/@codemirror/lang-markdown'),
        '@codemirror/language': resolve(__dirname, 'node_modules/@codemirror/language'),
        '@codemirror/language-data': resolve(__dirname, 'node_modules/@codemirror/language-data'),
        '@codemirror/search': resolve(__dirname, 'node_modules/@codemirror/search'),
        '@codemirror/state': resolve(__dirname, 'node_modules/@codemirror/state'),
        '@codemirror/view': resolve(__dirname, 'node_modules/@codemirror/view'),
        '@lezer/common': resolve(__dirname, 'node_modules/@lezer/common'),
        '@lezer/highlight': resolve(__dirname, 'node_modules/@lezer/highlight'),
        '@lezer/lr': resolve(__dirname, 'node_modules/@lezer/lr'),
        '@lezer/markdown': resolve(__dirname, 'node_modules/@lezer/markdown'),
      },
    },
  },
})
