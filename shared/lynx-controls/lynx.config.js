import { defineConfig } from '@lynx-js/rspeedy'
import { pluginReactLynx } from '@lynx-js/react-rsbuild-plugin'

export default defineConfig({
  plugins: [pluginReactLynx({ engineVersion: '3.6' })],
  source: { entry: { 'controls-v1': './src/index.tsx' } },
})
