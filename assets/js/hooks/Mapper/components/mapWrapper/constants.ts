import { CSSProperties } from 'react';
import { MiniMapPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';

export const MINI_MAP_PLACEMENT_OFFSETS = {
  [MiniMapPlacement.rightTop]: { default: '!top-[48px]', withLeftMenu: '!top-[48px] !right-[58px]' },
  [MiniMapPlacement.rightBottom]: { default: '!bottom-[0px]', withLeftMenu: '!bottom-[0px] !right-[58px]' },
  [MiniMapPlacement.leftTop]: { default: '!top-[48px] !left-[56px]', withLeftMenu: '!top-[48px] !left-[56px]' },
  [MiniMapPlacement.leftBottom]: { default: '!left-[56px] !bottom-[0px]', withLeftMenu: '!left-[56px] !bottom-[0px]' },
};

export const getMinimapPlacementStyle = (
  placement: MiniMapPlacement,
  isShowMenu: boolean,
  scale = 1,
): CSSProperties | undefined => {
  switch (placement) {
    case MiniMapPlacement.rightTop:
      return { top: 48 * scale, ...(isShowMenu ? {} : { right: 58 * scale }) };
    case MiniMapPlacement.rightBottom:
      return { bottom: 0, ...(isShowMenu ? {} : { right: 58 * scale }) };
    case MiniMapPlacement.leftTop:
      return { top: 48 * scale, left: 56 * scale };
    case MiniMapPlacement.leftBottom:
      return { bottom: 0, left: 56 * scale };
    case MiniMapPlacement.hide:
    default:
      return undefined;
  }
};
