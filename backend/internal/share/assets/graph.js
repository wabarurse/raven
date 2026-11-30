// Read-only web graph (WAB-45). Draws the anonymous shape the server injected
// as window.__RAVEN_GRAPH__ = { notes, missing, edges } — node counts and
// index pairs, no titles and no ids, so there is nothing here to label with.
// A subgraph page (WAB-251) injects { focus, depth, nodes, edges } instead:
// the notes around one published note, where a public note carries a label
// and the href of its own page, and everything else is an unnamed dot.
//
// It is a hand-rolled port of what the desktop draws with the Notes scope
// (the deleted Svelte UI's src/features/graph/ForceGraph.svelte over force-graph/d3-force):
// the same d3 force constants, the same palette, radius and link colours, the
// same zoom-to-fit and the same hover dimming. ~150 lines here mean the Go
// binary serves the page without any JS framework bundle; when the desktop
// graph's look changes, change it here too.
;(function () {
  'use strict'

  var data = window.__RAVEN_GRAPH__ || { notes: 0, missing: 0, edges: [] }
  var canvas = document.getElementById('graph')
  var empty = document.getElementById('graph-empty')
  var status = document.getElementById('graph-status')
  var ctx = canvas.getContext('2d')

  // ── Model ────────────────────────────────────────────────────────────────
  var nodes = []
  var focus = typeof data.focus === 'number' ? data.focus : -1
  if (Array.isArray(data.nodes)) {
    data.nodes.forEach(function (given, i) {
      nodes.push({ index: i, missing: !!given.missing, label: given.label || '', href: given.href || '', degree: 0, x: 0, y: 0, vx: 0, vy: 0 })
    })
  } else {
    var total = (data.notes || 0) + (data.missing || 0)
    for (var i = 0; i < total; i++) nodes.push({ index: i, missing: i >= data.notes, label: '', href: '', degree: 0, x: 0, y: 0, vx: 0, vy: 0 })
  }
  var links = []
  var neighbors = nodes.map(function () { return new Set() })
  for (var e = 0; e < data.edges.length; e++) {
    var pair = data.edges[e]
    var source = nodes[pair[0]]
    var target = nodes[pair[1]]
    if (!source || !target) continue
    links.push({ source: source, target: target })
    source.degree++
    target.degree++
    neighbors[source.index].add(target.index)
    neighbors[target.index].add(source.index)
  }
  // Node area grows with degree, exactly as the desktop does (`val = 1 + degree`).
  nodes.forEach(function (node) { node.val = 1 + node.degree })

  status.textContent = nodes.length + ' items · ' + links.length + ' links'
  if (!nodes.length) {
    empty.hidden = false
    canvas.hidden = true
    return
  }

  // ── Forces (d3-force defaults, as react-force-graph configures them) ─────
  var REPEL = 240            // display.repel default; charge strength is -REPEL
  var LINK_DISTANCE = 30
  var VELOCITY_DECAY = 0.4
  var ALPHA_MIN = 0.001
  var ALPHA_DECAY = 1 - Math.pow(ALPHA_MIN, 1 / 300)
  var COHESION = REPEL / 2400 // tui/src/engine/graph/cohesion.ts: gravity that balances the repel
  var alpha = 1

  // d3's phyllotaxis seeding: a deterministic spiral, so the layout settles the
  // same way on every load instead of jittering from random starts.
  var RADIUS = 10
  var ANGLE = Math.PI * (3 - Math.sqrt(5))
  nodes.forEach(function (node, at) {
    var r = RADIUS * Math.sqrt(0.5 + at)
    var a = at * ANGLE
    node.x = r * Math.cos(a)
    node.y = r * Math.sin(a)
  })

  // d3-force's link bias: the busier endpoint moves less.
  links.forEach(function (link) {
    var count = Math.min(link.source.degree, link.target.degree)
    link.strength = 1 / (count || 1)
    link.bias = link.source.degree / (link.source.degree + link.target.degree)
  })

  // A personal vault is hundreds of notes, so the naive O(n^2) repel is cheaper
  // than a quadtree — and it stops mattering once alpha decays and ticking ends.
  function repel() {
    for (var a = 0; a < nodes.length; a++) {
      for (var b = a + 1; b < nodes.length; b++) {
        var n1 = nodes[a]
        var n2 = nodes[b]
        var dx = n2.x - n1.x
        var dy = n2.y - n1.y
        var l = dx * dx + dy * dy
        if (l === 0) { dx = 1e-6; dy = 1e-6; l = 2e-12 }
        // d3's many-body form: w is negative for a repel, and dx points from
        // n1 to n2, so adding dx*w to n1 pushes n1 the other way.
        var w = (-REPEL * alpha) / l
        n1.vx += dx * w
        n1.vy += dy * w
        n2.vx -= dx * w
        n2.vy -= dy * w
      }
    }
  }

  function spring() {
    links.forEach(function (link) {
      var s = link.source
      var t = link.target
      var x = t.x + t.vx - s.x - s.vx
      var y = t.y + t.vy - s.y - s.vy
      var l = Math.sqrt(x * x + y * y) || 1e-6
      l = ((l - LINK_DISTANCE) / l) * alpha * link.strength
      x *= l
      y *= l
      t.vx -= x * link.bias
      t.vy -= y * link.bias
      s.vx += x * (1 - link.bias)
      s.vy += y * (1 - link.bias)
    })
  }

  function tick() {
    alpha += (0 - alpha) * ALPHA_DECAY
    repel()
    spring()
    // Gravity toward the origin keeps unlinked components beside the cluster.
    var k = COHESION * alpha
    nodes.forEach(function (node) {
      node.vx -= node.x * k
      node.vy -= node.y * k
      if (node.fx != null) { node.x = node.fx; node.vx = 0 }
      else { node.x += node.vx *= VELOCITY_DECAY }
      if (node.fy != null) { node.y = node.fy; node.vy = 0 }
      else { node.y += node.vy *= VELOCITY_DECAY }
    })
    // The `center` force only recentres the layout; it applies no attraction.
    var cx = 0
    var cy = 0
    nodes.forEach(function (node) { cx += node.x; cy += node.y })
    cx /= nodes.length
    cy /= nodes.length
    nodes.forEach(function (node) { node.x -= cx; node.y -= cy })
  }

  // ── View ─────────────────────────────────────────────────────────────────
  var view = { scale: 1, x: 0, y: 0 }
  var hover = null
  var drag = null
  var pan = null
  var fitted = false
  var ticks = 0

  function size() {
    var ratio = window.devicePixelRatio || 1
    var box = canvas.getBoundingClientRect()
    canvas.width = Math.max(1, Math.round(box.width * ratio))
    canvas.height = Math.max(1, Math.round(box.height * ratio))
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
    return { width: box.width, height: box.height }
  }
  var viewport = size()

  function fit() {
    var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity
    nodes.forEach(function (node) {
      if (node.x < minX) minX = node.x
      if (node.y < minY) minY = node.y
      if (node.x > maxX) maxX = node.x
      if (node.y > maxY) maxY = node.y
    })
    var pad = 55
    var scale = Math.min(
      (viewport.width - pad * 2) / Math.max(1, maxX - minX),
      (viewport.height - pad * 2) / Math.max(1, maxY - minY),
    )
    view.scale = Math.max(0.05, Math.min(scale, 2.5))
    view.x = viewport.width / 2 - ((minX + maxX) / 2) * view.scale
    view.y = viewport.height / 2 - ((minY + maxY) / 2) * view.scale
  }

  var toScreen = function (node) { return { x: node.x * view.scale + view.x, y: node.y * view.scale + view.y } }
  var toWorld = function (px, py) { return { x: (px - view.x) / view.scale, y: (py - view.y) / view.scale } }
  var radiusOf = function (node) { return Math.max(2, Math.sqrt(Math.max(node.val, 1)) * 1.7) }
  var LABEL_PX = 11 // the desktop paints 11px / zoom in world units: 11px on screen

  function draw() {
    ctx.save()
    ctx.fillStyle = '#1e1e1e'
    ctx.fillRect(0, 0, viewport.width, viewport.height)

    var lit = null
    if (hover !== null) {
      lit = new Set(neighbors[hover])
      lit.add(hover)
    }

    ctx.lineWidth = 1.5
    links.forEach(function (link) {
      var on = lit && lit.has(link.source.index) && lit.has(link.target.index)
      ctx.strokeStyle = !lit ? 'rgba(150,150,150,0.22)' : on ? 'rgba(168,139,250,0.65)' : 'rgba(150,150,150,0.2)'
      var a = toScreen(link.source)
      var b = toScreen(link.target)
      ctx.beginPath()
      ctx.moveTo(a.x, a.y)
      ctx.lineTo(b.x, b.y)
      ctx.stroke()
    })

    nodes.forEach(function (node) {
      var at = toScreen(node)
      var r = radiusOf(node) * view.scale
      ctx.globalAlpha = !lit || lit.has(node.index) ? 1 : 0.2
      ctx.fillStyle = node.index === hover || node.index === focus ? '#a88bfa' : node.missing ? '#666666' : '#b3b3b3'
      ctx.beginPath()
      ctx.arc(at.x, at.y, r, 0, Math.PI * 2)
      ctx.fill()
      if (node.index === focus) {
        // The note the page is about wears a ring, so it stands out in a crowd.
        ctx.strokeStyle = 'rgba(168,139,250,0.55)'
        ctx.lineWidth = 1.5
        ctx.beginPath()
        ctx.arc(at.x, at.y, r + 4, 0, Math.PI * 2)
        ctx.stroke()
      }
      if (node.label) {
        ctx.font = LABEL_PX + 'px sans-serif'
        ctx.fillStyle = '#bcbcbc'
        ctx.textAlign = 'center'
        ctx.textBaseline = 'top'
        ctx.fillText(node.label, at.x, at.y + r + LABEL_PX * 0.3)
      }
    })
    ctx.globalAlpha = 1
    ctx.restore()
  }

  function frame() {
    if (alpha > ALPHA_MIN || drag) {
      tick()
      // Keep the whole graph framed while it settles; once the simulation
      // stops, frame it one last time and leave the camera to the reader.
      if (!fitted && ++ticks >= 8) fit()
    } else if (!fitted) {
      fit()
      fitted = true
    }
    draw()
    requestAnimationFrame(frame)
  }

  function nodeAt(px, py) {
    var point = toWorld(px, py)
    var found = null
    var best = Infinity
    nodes.forEach(function (node) {
      var dx = node.x - point.x
      var dy = node.y - point.y
      var d = dx * dx + dy * dy
      // Same generous hit area the desktop paints for the pointer.
      var reach = Math.max(9, Math.sqrt(node.val) * 4)
      if (d < reach * reach && d < best) { best = d; found = node }
    })
    return found
  }

  var pointer = function (event) {
    var box = canvas.getBoundingClientRect()
    return { x: event.clientX - box.left, y: event.clientY - box.top }
  }

  canvas.addEventListener('pointermove', function (event) {
    var at = pointer(event)
    if (drag) {
      var point = toWorld(at.x, at.y)
      drag.fx = point.x
      drag.fy = point.y
      alpha = Math.max(alpha, 0.3)
      return
    }
    if (pan) {
      view.x += at.x - pan.x
      view.y += at.y - pan.y
      pan = at
      return
    }
    var node = nodeAt(at.x, at.y)
    hover = node ? node.index : null
    canvas.style.cursor = node ? 'pointer' : 'grab'
  })

  var pressed = null // where the pointer went down, to tell a click from a drag

  canvas.addEventListener('pointerdown', function (event) {
    var at = pointer(event)
    var node = nodeAt(at.x, at.y)
    canvas.setPointerCapture(event.pointerId)
    // The reader is steering now: stop re-framing under them.
    fitted = true
    pressed = { x: at.x, y: at.y, node: node }
    if (node) { drag = node; node.fx = node.x; node.fy = node.y } else { pan = at }
  })

  function endPointer(event) {
    if (drag) {
      // Hand the node back to the simulation, as the desktop does on drag end.
      drag.fx = null
      drag.fy = null
      alpha = Math.max(alpha, 0.3)
      drag = null
    }
    pan = null
    if (event && canvas.hasPointerCapture(event.pointerId)) canvas.releasePointerCapture(event.pointerId)
  }
  canvas.addEventListener('pointerup', function (event) {
    var was = pressed
    pressed = null
    endPointer(event)
    // A press that did not move is a click: a named node opens its note page.
    if (!was || !was.node || !was.node.href || event.button !== 0) return
    var at = pointer(event)
    if (Math.hypot(at.x - was.x, at.y - was.y) > 3) return
    window.location.href = was.node.href
  })
  canvas.addEventListener('pointercancel', function (event) { pressed = null; endPointer(event) })
  canvas.addEventListener('pointerleave', function () { if (!drag && !pan) hover = null })

  canvas.addEventListener('wheel', function (event) {
    event.preventDefault()
    var at = pointer(event)
    var before = toWorld(at.x, at.y)
    view.scale = Math.max(0.05, Math.min(12, view.scale * Math.pow(0.999, event.deltaY)))
    var after = toWorld(at.x, at.y)
    view.x += (after.x - before.x) * view.scale
    view.y += (after.y - before.y) * view.scale
  }, { passive: false })

  window.addEventListener('resize', function () { viewport = size(); fitted = false; ticks = 0 })

  var recenter = document.getElementById('graph-recenter')
  if (recenter) {
    recenter.addEventListener('click', function () {
      fit()
      alpha = Math.max(alpha, 0.3)
    })
  }

  requestAnimationFrame(frame)
})()
