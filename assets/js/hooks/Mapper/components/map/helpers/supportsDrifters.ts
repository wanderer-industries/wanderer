import { SOLAR_SYSTEM_CLASS_IDS } from '@/hooks/Mapper/components/map/constants.ts';

export const supportsDrifters = (systemClass?: number, isShattered = false) =>
  systemClass === SOLAR_SYSTEM_CLASS_IDS.c5 ||
  systemClass === SOLAR_SYSTEM_CLASS_IDS.c6 ||
  (systemClass === SOLAR_SYSTEM_CLASS_IDS.c4 && Boolean(isShattered));
