import { root, useEffect, useInitData, useState } from '@lynx-js/react'
import { mountPage } from './renderer.js'

function label(node) {
  return node.text + node.children.map(label).join('')
}

function draw(node, key) {
  const value = label(node)
  const props = node.props
  switch (node.tag) {
    case '#comment': return null
    case 'VBtn':
      return <view key={key} accessibility-element={true} accessibility-label={value} accessibility-trait="button"
        style={{padding: '12px', opacity: props.disabled ? 0.5 : 1, backgroundColor: '#e2ecfe'}}
        bindtap={() => { if (!props.disabled && props.disabled !== '') props.onClick?.() }}>
        <text style={{color: '#163d7d'}}>{value}</text>
      </view>
    case 'VSwitch': {
      const title = props.label + (props.modelValue ? ' · 开' : ' · 关')
      return <view key={key} accessibility-element={true} accessibility-label={title} accessibility-trait="button"
        style={{padding: '12px'}} bindtap={() => {
          if (!props.disabled && props.disabled !== '') props['onUpdate:modelValue']?.(!props.modelValue)
        }}><text>{title}</text></view>
    }
    case 'VCardTitle':
      return <text key={key} style={{fontSize: '20px', fontWeight: 'bold'}}>{value}</text>
    case '#text':
    case 'p':
    case 'span':
      return <text key={key}>{value}</text>
    default:
      return <view key={key} style={{padding: node.tag === 'VCard' ? '12px' : '0px', flexDirection: node.tag === 'VRow' ? 'row' : 'column'}}>
        {node.text ? <text>{node.text}</text> : null}{node.children.map(draw)}
      </view>
  }
}

function PluginHost() {
  const data = useInitData()
  const [content, setContent] = useState(null)
  useEffect(() => {
    let disposed = false
    let unmount
    const emit = (name, value = {}) => NativeModules.MoviePilotPlugin.dispatch(name, JSON.stringify(value))
    import(/* webpackIgnore: true */ data.bundleUrl, { with: { type: 'component' } }).then(module => {
      if (disposed) return
      unmount = mountPage(module.createPages, data.entry, {
        initialConfig: data.initialConfig, model: data.initialConfig,
        onSave: config => emit('save', config),
        onClose: () => emit('close'), onSwitch: () => emit('switch'),
        onNavigate: navKey => emit('navigate', navKey),
      }, nodes => setContent(nodes.map(draw)))
    }).catch(() => { if (!disposed) setContent(<text>无法加载 Lynx 插件数据页。</text>) })
    return () => { disposed = true; unmount?.() }
  }, [])
  return <scroll-view scroll-orientation="vertical" style={{width: '100%', height: '100%', backgroundColor: '#ffffff'}}>{content}</scroll-view>
}

root.render(<PluginHost />)
