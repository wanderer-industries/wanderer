import { SOLAR_SYSTEM_CLASS_IDS } from '@/hooks/Mapper/components/map/constants';
import { supportsDrifters } from './supportsDrifters';

describe('supportsDrifters', () => {
  it('returns true for C5, C6 (regular or shattered), and C4 shattered', () => {
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c5, false)).toBe(true);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c5, true)).toBe(true);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c6, false)).toBe(true);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c6, true)).toBe(true);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c4, true)).toBe(true);
  });

  it('returns false for regular C4 and other system classes', () => {
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c4, false)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c4)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c1, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c2, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c3, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.c13, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.thera, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.sentinel, true)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.hs)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.ls)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.ns)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.pochven)).toBe(false);
    expect(supportsDrifters(SOLAR_SYSTEM_CLASS_IDS.zarzakh)).toBe(false);
    expect(supportsDrifters(undefined)).toBe(false);
  });
});
