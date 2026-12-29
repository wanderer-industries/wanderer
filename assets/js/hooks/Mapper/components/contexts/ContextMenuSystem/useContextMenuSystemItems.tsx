import {
  useLabelsMenu,
  useStatusMenu,
  useTagMenu,
  useUserRoute,
} from '@/hooks/Mapper/components/contexts/ContextMenuSystem/hooks';
import { useMemo } from 'react';
import { getSystemById } from '@/hooks/Mapper/helpers';
import classes from './ContextMenuSystem.module.scss';
import { PrimeIcons } from 'primereact/api';
import { ContextMenuSystemProps } from '@/hooks/Mapper/components/contexts';
import { useJumpMenu, useWaypointMenu } from '@/hooks/Mapper/components/contexts/hooks';
import { FastSystemActions } from '@/hooks/Mapper/components/contexts/components';
import { useMapCheckPermissions } from '@/hooks/Mapper/mapRootProvider/hooks/api';
import { UserPermission } from '@/hooks/Mapper/types/permissions.ts';
import { isWormholeSpace } from '@/hooks/Mapper/components/map/helpers/isWormholeSpace.ts';
import { getSystemStaticInfo } from '@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic';
import { MapAddIcon, MapDeleteIcon } from '@/hooks/Mapper/icons';
import { PingType } from '@/hooks/Mapper/types';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { useIsIntelInherited } from '@/hooks/Mapper/hooks';
import clsx from 'clsx';
import { MenuItem } from 'primereact/menuitem';
import { MenuItemWithInfo, WdMenuItem } from '@/hooks/Mapper/components/ui-kit';

export const useContextMenuSystemItems = ({
  onDeleteSystem,
  onLockToggle,
  onHubToggle,
  onUserHubToggle,
  onTogglePing,
  onSystemTag,
  onSystemStatus,
  onSystemLabels,
  onSyncIntel,
  onCustomLabelDialog,
  onOpenSettings,
  onJumpFrom,
  onJumpTo,
  onWaypointSet,
  systemId,
  hubs,
  userHubs,
  systems,
}: Omit<ContextMenuSystemProps, 'contextMenuRef'>) => {
  const {
    data: { pings, isSubscriptionActive },
  } = useMapRootState();

  // Intel-managed fields are owned by the source map, so their menus are
  // read-only here — but only for systems the source map actually has.
  const hasIntelSource = useIsIntelInherited(systemId);

  const getTags = useTagMenu(systems, systemId, onSystemTag, hasIntelSource);
  const getStatus = useStatusMenu(systems, systemId, onSystemStatus, hasIntelSource);
  const getLabels = useLabelsMenu(systems, systemId, onSystemLabels, onCustomLabelDialog, hasIntelSource);
  const getJumpMenu = useJumpMenu({ onJumpFrom, onJumpTo });
  const getWaypointMenu = useWaypointMenu(onWaypointSet);
  const canLockSystem = useMapCheckPermissions([UserPermission.LOCK_SYSTEM]);
  const canUpdateSystem = useMapCheckPermissions([UserPermission.UPDATE_SYSTEM]);
  const canDeleteSystem = useMapCheckPermissions([UserPermission.DELETE_SYSTEM]);
  const getUserRoutes = useUserRoute({ userHubs, systemId, onUserHubToggle });

  const ping = useMemo(() => (pings.length === 1 ? pings[0] : undefined), [pings]);
  const isShowPingBtn = useMemo(() => {
    if (!isSubscriptionActive) {
      return false;
    }

    if (pings.length === 0) {
      return true;
    }

    return pings[0].solar_system_id === systemId;
  }, [isSubscriptionActive, pings, systemId]);

  return useMemo((): MenuItem[] => {
    const system = systemId ? getSystemById(systems, systemId) : undefined;
    const systemStaticInfo = getSystemStaticInfo(systemId)!;

    const hasPing = ping?.solar_system_id === systemId;

    if (!system || !systemId) {
      return [];
    }

    const jumpItems = getJumpMenu(systemId, systemStaticInfo.system_class);

    return [
      {
        className: classes.FastActions,
        template: () => {
          return (
            <FastSystemActions
              systemId={systemId}
              systemName={systemStaticInfo.solar_system_name}
              regionName={systemStaticInfo.region_name}
              isWH={isWormholeSpace(systemStaticInfo.system_class)}
              showEdit
              onOpenSettings={onOpenSettings}
            />
          );
        },
      },
      { separator: true },
      getTags(),
      getStatus(),
      ...getLabels(),
      ...getWaypointMenu(systemId, systemStaticInfo.system_class),
      {
        label: !hubs.includes(systemId) ? 'Add Route' : 'Remove Route',
        icon: !hubs.includes(systemId) ? (
          <MapAddIcon className="mr-1 relative left-[-2px]" />
        ) : (
          <MapDeleteIcon className="mr-1 relative left-[-2px]" />
        ),
        command: onHubToggle,
      },
      ...getUserRoutes(),
      ...(jumpItems.length > 0 ? [{ separator: true }, ...jumpItems] : []),
      { separator: true },
      {
        command: () => onTogglePing(PingType.Rally, systemId, ping?.id, hasPing),
        disabled: !isShowPingBtn,
        template: () => {
          const iconClasses = clsx({
            'pi text-cyan-400 hero-signal': !hasPing,
            'pi text-red-400 hero-signal-slash': hasPing,
          });

          if (isShowPingBtn) {
            return (
              <WdMenuItem icon={iconClasses} className="!ml-[-2px]">
                {!hasPing ? 'Ping: RALLY' : 'Cancel: RALLY'}
              </WdMenuItem>
            );
          }

          return (
            <MenuItemWithInfo
              infoTitle="Locked. Ping can be set only for one system."
              infoClass="pi-lock text-stone-500 mr-[12px]"
            >
              <WdMenuItem disabled icon={iconClasses} className="!ml-[-2px]">
                {!hasPing ? 'Ping: RALLY' : 'Cancel: RALLY'}
              </WdMenuItem>
            </MenuItemWithInfo>
          );
        },
      },
      ...(system.locked && canLockSystem
        ? [
            {
              label: 'Unlock',
              icon: PrimeIcons.LOCK_OPEN,
              command: onLockToggle,
            },
          ]
        : []),
      ...(!system.locked && canLockSystem
        ? [
            {
              label: 'Lock',
              icon: PrimeIcons.LOCK,
              command: onLockToggle,
            },
          ]
        : []),

      ...(hasIntelSource && canUpdateSystem
        ? [
            {
              label: 'Sync Intel',
              icon: clsx(PrimeIcons.SYNC, 'text-blue-400'),
              command: onSyncIntel,
            },
          ]
        : []),

      ...(canDeleteSystem && !system.locked
        ? [
            { separator: true },
            {
              command: onDeleteSystem,
              disabled: hasPing,
              template: () => {
                if (!hasPing) {
                  return <WdMenuItem icon="text-red-400 pi pi-trash">Delete</WdMenuItem>;
                }

                return (
                  <MenuItemWithInfo
                    infoTitle="Locked. System can not be deleted until ping set."
                    infoClass="pi-lock text-stone-500 mr-[12px]"
                  >
                    <WdMenuItem disabled icon="text-red-400 pi pi-trash">
                      Delete
                    </WdMenuItem>
                  </MenuItemWithInfo>
                );
              },
            },
          ]
        : []),
    ];
  }, [
    systemId,
    systems,
    getTags,
    getStatus,
    getLabels,
    getJumpMenu,
    getWaypointMenu,
    getUserRoutes,
    hubs,
    onHubToggle,
    canLockSystem,
    onLockToggle,
    canUpdateSystem,
    canDeleteSystem,
    onDeleteSystem,
    onOpenSettings,
    onTogglePing,
    onSyncIntel,
    ping,
    isShowPingBtn,
    hasIntelSource,
  ]);
};
