import * as Vue from '@vue/runtime-core'

/** Vue 自定义渲染器维护组件与响应式作用域。每轮更新将当前节点树交给 Lynx 控件绘制。 */
export function mountPage(createPages, entry, props, publish) {
  const node = (tag, text = '') => ({ tag, text, props: {}, children: [], parent: null })
  const root = node('root')
  let queued = false
  let active = true
  function update() {
    if (queued) return
    queued = true
    Vue.nextTick(() => {
      queued = false
      if (active) publish(root.children)
    })
  }
  function remove(child) {
    if (child.parent) {
      const siblings = child.parent.children
      siblings.splice(siblings.indexOf(child), 1)
      child.parent = null
      update()
    }
  }
  const renderer = Vue.createRenderer({
    createElement: tag => node(tag),
    createText: text => node('#text', text),
    createComment: () => node('#comment'),
    setText(child, text) { child.text = text; update() },
    setElementText(child, text) {
      child.children.forEach(item => { item.parent = null })
      child.children = []
      child.text = text
      update()
    },
    parentNode: child => child.parent,
    nextSibling(child) {
      const siblings = child.parent?.children
      return siblings?.[siblings.indexOf(child) + 1] ?? null
    },
    insert(child, parent, anchor) {
      remove(child)
      child.parent = parent
      const index = parent.children.indexOf(anchor)
      parent.children.splice(index < 0 ? parent.children.length : index, 0, child)
      update()
    },
    remove,
    patchProp(child, key, previous, value) { child.props[key] = value; update() },
  })
  const component = createPages(Vue)[entry]
  if (!component) throw Error('插件缺少入口 ' + entry)
  const app = renderer.createApp(component, props)
  for (const name of ['VCard', 'VCardTitle', 'VCardText', 'VRow', 'VCol', 'VBtn', 'VSwitch']) {
    app.component(name, (attrs, { slots }) => Vue.h(name, attrs, slots.default?.()))
  }
  app.mount(root)
  return () => { active = false; app.unmount() }
}
