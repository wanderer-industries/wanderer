import { CSSProperties } from 'react';
import { MiniMapPlacement, ZoomBarPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';

export const MINI_MAP_WIDTH = 200;
export const ZOOM_BAR_MINIMAP_GAP = 12;

const getPlacementStyle = (placement: string, isShowMenu: boolean): CSSProperties | undefined => {
  if (placement === 'hide') {
    return undefined;
  }

  const isRight = placement === 'rightTop' || placement === 'rightBottom';
  const isTop = placement === 'rightTop' || placement === 'leftTop';
  const style: CSSProperties = isTop ? { top: 48 } : { bottom: 0 };

  if (isRight) {
    style.right = isShowMenu ? 15 : 58;
  } else {
    style.left = 56;
  }

  return style;
};

export const getMinimapStyle = (placement: MiniMapPlacement, isShowMenu: boolean): CSSProperties | undefined => {
  const position = getPlacementStyle(placement, isShowMenu);
  return position ? { ...position, width: MINI_MAP_WIDTH } : undefined;
};

export const getZoomBarStyle = (
  zoomBarPlacement: ZoomBarPlacement,
  minimapPlacement: MiniMapPlacement,
  isShowMenu: boolean,
  showMinimap: boolean,
): CSSProperties | undefined => {
  const position = getPlacementStyle(zoomBarPlacement, isShowMenu);
  if (!position) {
    return undefined;
  }

  if (showMinimap && zoomBarPlacement.toString() === minimapPlacement.toString()) {
    if (zoomBarPlacement === ZoomBarPlacement.rightTop || zoomBarPlacement === ZoomBarPlacement.rightBottom) {
      position.right = Number(position.right) + MINI_MAP_WIDTH + ZOOM_BAR_MINIMAP_GAP;
    } else {
      position.left = Number(position.left) + MINI_MAP_WIDTH + ZOOM_BAR_MINIMAP_GAP;
    }
  }

  return position;
};
