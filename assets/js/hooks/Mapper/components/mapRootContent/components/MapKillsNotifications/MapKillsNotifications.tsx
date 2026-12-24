import clsx from 'clsx';
import { Toast } from 'primereact/toast';
import type { FC } from 'react';

import { PingsPlacement } from '@/hooks/Mapper/mapRootProvider/types.ts';
import styles from './MapKillsNotifications.module.scss';
import { useMapKillsNotifications } from './useMapKillsNotifications.tsx';

export interface MapKillsNotificationsProps {}

export const MapKillsNotifications: FC<MapKillsNotificationsProps> = () => {
  const { toastRef, hasPing, isShowMenu, pingsPlacement } = useMapKillsNotifications();
  const hasRightTopPing = hasPing && pingsPlacement === PingsPlacement.rightTop;
  const topOffsetClass = hasRightTopPing ? '!top-[9.75rem]' : '!top-[3.5rem]';
  const rightOffsetClass = isShowMenu ? '!right-[1.25rem]' : '!right-[4rem]';

  return (
    <Toast
      ref={toastRef}
      position="top-right"
      className={clsx('!max-w-[30rem]', styles.toastList, topOffsetClass, rightOffsetClass)}
    />
  );
};
