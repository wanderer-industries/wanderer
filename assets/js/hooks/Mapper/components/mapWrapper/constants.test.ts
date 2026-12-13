import { MiniMapPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';
import { getMinimapPlacementStyle } from './constants.ts';

describe('getMinimapPlacementStyle', () => {
  it('offsets minimap cleanly around scaled topbar and sidebars', () => {
    expect(getMinimapPlacementStyle(MiniMapPlacement.rightBottom, false, 1.5)).toEqual({
      bottom: 0,
      right: 87,
    });
    expect(getMinimapPlacementStyle(MiniMapPlacement.rightTop, true, 1.5)).toEqual({
      top: 72,
    });
    expect(getMinimapPlacementStyle(MiniMapPlacement.leftTop, false, 1.5)).toEqual({
      top: 72,
      left: 84,
    });
    expect(getMinimapPlacementStyle(MiniMapPlacement.leftBottom, true, 0.5)).toEqual({
      bottom: 0,
      left: 28,
    });
  });

  it('returns undefined when minimap is hidden', () => {
    expect(getMinimapPlacementStyle(MiniMapPlacement.hide, false, 1.5)).toBeUndefined();
  });
});
