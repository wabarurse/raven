export const COHESION_PER_REPEL = 1 / 2400;
export function cohesionStrength(repel: number): number {
    return Number.isFinite(repel) && repel > 0 ? repel * COHESION_PER_REPEL : 0;
}
