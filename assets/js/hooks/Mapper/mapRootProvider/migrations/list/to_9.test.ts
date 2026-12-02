import { to_9 } from './to_9.ts';
import { ZoomBarPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';

describe('to_9', () => {
  it('adds the default zoom bar placement', () => {
    const migrated = to_9.up({ interface: { minimapPlacement: 'rightBottom' } });

    expect(migrated.interface.zoomBarPlacement).toBe(ZoomBarPlacement.rightBottom);
  });

  it('preserves an existing zoom bar placement', () => {
    const migrated = to_9.up({ interface: { zoomBarPlacement: ZoomBarPlacement.leftTop } });

    expect(migrated.interface.zoomBarPlacement).toBe(ZoomBarPlacement.leftTop);
  });
});
