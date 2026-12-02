import { MigrationStructure, ZoomBarPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';

export const to_9: MigrationStructure = {
  to: 9,
  up: prev => ({
    ...prev,
    interface: {
      ...prev?.interface,
      zoomBarPlacement: prev?.interface?.zoomBarPlacement ?? ZoomBarPlacement.rightBottom,
    },
  }),
};
