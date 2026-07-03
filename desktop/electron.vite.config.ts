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
        '@notes-engine': resolve(__dirname, '../shared/notesEngine/src'),
        '@hnote-engine': resolve(__dirname, '../shared/hnoteEngine/src'),
        // Pin shared code's external deps to desktop's own node_modules so that
        // files outside the desktop/ tree resolve correctly.
        'react': resolve(__dirname, 'node_modules/react'),
        'react/jsx-runtime': resolve(__dirname, 'node_modules/react/jsx-runtime'),
        '@tanstack/react-query': resolve(__dirname, 'node_modules/@tanstack/react-query'),
      },
    },
  },
})
