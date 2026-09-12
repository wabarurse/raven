module.exports = function (api) {
  api.cache(true)
  return {
    presets: ['babel-preset-expo'],
    plugins: [
      [
        '@tamagui/babel-plugin',
        {
          components: ['tamagui'],
          config: './tamagui.config.ts',
          // disable extraction in dev for faster builds
          disableExtraction: process.env.NODE_ENV === 'development',
        },
      ],
      [
        'module-resolver',
        {
          alias: {
            '@notes-engine': 'notes-engine',
            '@hnote-engine/sync/scheduler': 'hnote-engine/src/sync/scheduler',
            '@hnote-engine': 'hnote-engine',
            '@graph/model': 'graph/src/model',
            '@graph/degree': 'graph/src/degree',
            '@graph/types': 'graph/src/types',
            '@graph': 'graph',
          },
        },
      ],
    ],
  }
}
