import { getMinimapStyle, getZoomBarStyle } from './constants.ts';
import { MiniMapPlacement, ZoomBarPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';

describe('zoom bar placement', () => {
  it('aligns beside a right-side minimap with matching outer margins', () => {
    expect(getZoomBarStyle(ZoomBarPlacement.rightBottom, MiniMapPlacement.rightBottom, true, true)).toEqual({
      bottom: 0,
      right: 227,
    });
    expect(getMinimapStyle(MiniMapPlacement.rightBottom, true)).toEqual({
      bottom: 0,
      right: 15,
      width: 200,
    });
  });

  it('aligns beside a left-side minimap with matching outer margins', () => {
    expect(getZoomBarStyle(ZoomBarPlacement.leftTop, MiniMapPlacement.leftTop, true, true)).toEqual({
      top: 48,
      left: 268,
    });
  });

  it('uses the selected corner independently when the minimap is elsewhere', () => {
    expect(getZoomBarStyle(ZoomBarPlacement.leftBottom, MiniMapPlacement.rightBottom, false, true)).toEqual({
      bottom: 0,
      left: 56,
    });
  });

  it('hides the zoom bar when requested', () => {
    expect(getZoomBarStyle(ZoomBarPlacement.hide, MiniMapPlacement.rightBottom, false, true)).toBeUndefined();
  });
});
