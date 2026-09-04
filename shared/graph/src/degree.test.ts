import { describe, expect, it } from 'vitest'
import { compareByDegree, degreeFor, entityDegrees, graphLabelFontSize } from './degree'

describe('graph degree metrics', () => {
  it('counts every incident link for both endpoints', () => {
    const degrees = entityDegrees([
      { entityAType: 'note', entityAId: 'one', entityBType: 'note', entityBId: 'two' },
      { entityAType: 'note', entityAId: 'one', entityBType: 'habit', entityBId: 'three' },
    ])

    expect(degreeFor(degrees, 'note', 'one')).toBe(2)
    expect(degreeFor(degrees, 'note', 'two')).toBe(1)
    expect(degreeFor(degrees, 'habit', 'three')).toBe(1)
    expect(degreeFor(degrees, 'event', 'missing')).toBe(0)
  })

  it('gives higher-degree nodes larger labels', () => {
    expect(graphLabelFontSize(5)).toBeGreaterThan(graphLabelFontSize(2))
    expect(graphLabelFontSize(2)).toBeGreaterThan(graphLabelFontSize(0))
  })

  it('orders link suggestions from highest degree to lowest', () => {
    const degrees = entityDegrees([
      { entityAType: 'note', entityAId: 'popular', entityBType: 'note', entityBId: 'one' },
      { entityAType: 'note', entityAId: 'popular', entityBType: 'note', entityBId: 'two' },
      { entityAType: 'note', entityAId: 'middle', entityBType: 'note', entityBId: 'three' },
    ])
    const suggestions = [
      { type: 'note', id: 'unlinked' },
      { type: 'note', id: 'middle' },
      { type: 'note', id: 'popular' },
    ]

    suggestions.sort((a, b) => compareByDegree(degrees, a, b))

    expect(suggestions.map((item) => item.id)).toEqual(['popular', 'middle', 'unlinked'])
  })
})
