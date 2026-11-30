import { describe, expect, it } from 'bun:test';
import { compareByDegree, degreeFor, entityDegrees } from '../../src/engine/graph/degree';
import { COHESION_PER_REPEL, cohesionStrength } from '../../src/engine/graph/cohesion';
describe('graph degree metrics', () => {
    it('counts every incident link for both endpoints', () => {
        const degrees = entityDegrees([
            { entityAType: 'note', entityAId: 'one', entityBType: 'note', entityBId: 'two' },
            { entityAType: 'note', entityAId: 'one', entityBType: 'file', entityBId: 'three' },
        ]);
        expect(degreeFor(degrees, 'note', 'one')).toBe(2);
        expect(degreeFor(degrees, 'note', 'two')).toBe(1);
        expect(degreeFor(degrees, 'file', 'three')).toBe(1);
        expect(degreeFor(degrees, 'hnote', 'missing')).toBe(0);
    });
    it('orders link suggestions from highest degree to lowest', () => {
        const degrees = entityDegrees([
            { entityAType: 'note', entityAId: 'popular', entityBType: 'note', entityBId: 'one' },
            { entityAType: 'note', entityAId: 'popular', entityBType: 'note', entityBId: 'two' },
            { entityAType: 'note', entityAId: 'middle', entityBType: 'note', entityBId: 'three' },
        ]);
        const suggestions = [
            { type: 'note', id: 'unlinked' },
            { type: 'note', id: 'middle' },
            { type: 'note', id: 'popular' },
        ];
        suggestions.sort((a, b) => compareByDegree(degrees, a, b));
        expect(suggestions.map((item) => item.id)).toEqual(['popular', 'middle', 'unlinked']);
    });
});
describe('cohesionStrength', () => {
    it('follows the repel strength so the balance holds at every slider position', () => {
        expect(cohesionStrength(240)).toBeCloseTo(240 * COHESION_PER_REPEL);
        expect(cohesionStrength(800)).toBeCloseTo(800 * COHESION_PER_REPEL);
        expect(cohesionStrength(800) / cohesionStrength(20)).toBeCloseTo(40);
    });
    it('is inert for a missing or nonsensical repel', () => {
        expect(cohesionStrength(0)).toBe(0);
        expect(cohesionStrength(-240)).toBe(0);
        expect(cohesionStrength(Number.NaN)).toBe(0);
    });
});
