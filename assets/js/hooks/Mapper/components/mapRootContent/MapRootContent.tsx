import Topbar from '@/hooks/Mapper/components/topbar/Topbar.tsx';
import { MapInterface } from '@/hooks/Mapper/components/mapInterface/MapInterface.tsx';
import Layout from '@/hooks/Mapper/components/layout/Layout.tsx';
import { MapWrapper } from '@/hooks/Mapper/components/mapWrapper/MapWrapper.tsx';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { useCallback, useState } from 'react';
import { OnTheMap, RightBar } from '@/hooks/Mapper/components/mapRootContent/components';
import { MapContextMenu } from '@/hooks/Mapper/components/mapRootContent/components/MapContextMenu/MapContextMenu.tsx';
import { useSkipContextMenu } from '@/hooks/Mapper/hooks/useSkipContextMenu';
import { MapSettings } from '@/hooks/Mapper/components/mapRootContent/components/MapSettings';
import { CharacterActivity } from '@/hooks/Mapper/components/mapRootContent/components/CharacterActivity';
import { WormholeSignaturesDialog } from '@/hooks/Mapper/components/mapRootContent/components/WormholeSignaturesDialog';
import { useCharacterActivityHandlers } from './hooks/useCharacterActivityHandlers';
import { TrackingDialog } from '@/hooks/Mapper/components/mapRootContent/components/TrackingDialog';
import { useMapEventListener } from '@/hooks/Mapper/events';
import { Commands } from '@/hooks/Mapper/types';
import { PingsInterface } from '@/hooks/Mapper/components/mapInterface/components';
import { OldSettingsDialog } from '@/hooks/Mapper/components/mapRootContent/components/OldSettingsDialog.tsx';
import { TopSearch } from '@/hooks/Mapper/components/mapRootContent/components/TopSearch';
import { JumpPlanner, JumpPlannerInitialSystem } from '@/hooks/Mapper/components/mapRootContent/components/JumpPlanner';
import { MapKillsNotifications } from './components/MapKillsNotifications/MapKillsNotifications.tsx';
import clsx from 'clsx';

interface JumpPlannerDialogState {
  visible: boolean;
  initialSystem: JumpPlannerInitialSystem | null;
}

const CLOSED_JUMP_PLANNER_STATE: JumpPlannerDialogState = {
  visible: false,
  initialSystem: null,
};

export interface MapRootContentProps {}

// eslint-disable-next-line no-empty-pattern
export const MapRootContent = ({}: MapRootContentProps) => {
  const {
    storedSettings: { interfaceSettings, isReady, hasOldSettings },
    data,
  } = useMapRootState();
  const { isShowMenu } = interfaceSettings;
  const { showCharacterActivity } = data;
  const { handleHideCharacterActivity } = useCharacterActivityHandlers();

  const themeClass = `${interfaceSettings.theme ?? 'default'}-theme`;

  const [showOnTheMap, setShowOnTheMap] = useState(false);
  const [showMapSettings, setShowMapSettings] = useState(false);
  const [showTrackingDialog, setShowTrackingDialog] = useState(false);
  const [showWormholeList, setShowWormholeList] = useState(false);
  const [jumpPlannerState, setJumpPlannerState] = useState<JumpPlannerDialogState>(CLOSED_JUMP_PLANNER_STATE);

  /* Important Notice - this solution needs for use one instance of MapInterface */
  const mapInterface = isReady ? <MapInterface /> : null;

  const handleShowOnTheMap = useCallback(() => setShowOnTheMap(true), []);
  const handleShowMapSettings = useCallback(() => setShowMapSettings(true), []);
  const handleShowTrackingDialog = useCallback(() => setShowTrackingDialog(true), []);
  const handleShowWormholesReference = useCallback(() => setShowWormholeList(true), []);
  const handleShowJumpPlanner = useCallback(() => {
    setJumpPlannerState({ visible: true, initialSystem: null });
  }, []);
  const handleShowJumpPlannerForSystem = useCallback((initialSystem: JumpPlannerInitialSystem) => {
    setJumpPlannerState({ visible: true, initialSystem });
  }, []);
  const handleHideJumpPlanner = useCallback(() => {
    setJumpPlannerState(CLOSED_JUMP_PLANNER_STATE);
  }, []);

  useMapEventListener(event => {
    if (event.name === Commands.showTracking) {
      setShowTrackingDialog(true);
      return true;
    }

    if (event.name === Commands.showJumpPlanner) {
      handleShowJumpPlannerForSystem(event.data as JumpPlannerInitialSystem);
      return true;
    }
  });

  useSkipContextMenu();

  return (
    <div className={clsx(themeClass, 'relative w-full h-full overflow-hidden')}>
      <Layout map={<MapWrapper onShowJumpPlanner={handleShowJumpPlannerForSystem} />}>
        <div className="absolute top-0 left-14 right-0 bottom-0 flex pointer-events-none">
          {!isShowMenu ? (
            <>
              <div className="flex-1 min-w-0 h-full flex flex-col pointer-events-none">
                <div className="shrink-0">
                  <Topbar />
                </div>
                <div className="flex-1 min-h-0 relative pointer-events-none">{mapInterface}</div>
              </div>
              <div className="w-14 shrink-0 h-full pointer-events-auto">
                <RightBar
                  onShowOnTheMap={handleShowOnTheMap}
                  onShowMapSettings={handleShowMapSettings}
                  onShowTrackingDialog={handleShowTrackingDialog}
                  onShowWormholesReference={handleShowWormholesReference}
                  onShowJumpPlanner={handleShowJumpPlanner}
                  additionalContent={<PingsInterface hasLeftOffset />}
                />
              </div>
            </>
          ) : (
            <div className="flex-1 min-w-0 h-full flex flex-col pointer-events-none">
              <div className="shrink-0">
                <Topbar>
                  <div className="flex items-center ml-1">
                    <TopSearch />
                    <PingsInterface />
                    <MapContextMenu
                      onShowOnTheMap={handleShowOnTheMap}
                      onShowMapSettings={handleShowMapSettings}
                      onShowTrackingDialog={handleShowTrackingDialog}
                      onShowWormholesReference={handleShowWormholesReference}
                      onShowJumpPlanner={handleShowJumpPlanner}
                    />
                  </div>
                </Topbar>
              </div>
              <div className="flex-1 min-h-0 relative pointer-events-none">{mapInterface}</div>
            </div>
          )}
        </div>
        <OnTheMap show={showOnTheMap} onHide={() => setShowOnTheMap(false)} />
        {showMapSettings && <MapSettings visible={showMapSettings} onHide={() => setShowMapSettings(false)} />}
        {showCharacterActivity && (
          <CharacterActivity visible={showCharacterActivity} onHide={handleHideCharacterActivity} />
        )}
        {showTrackingDialog && (
          <TrackingDialog visible={showTrackingDialog} onHide={() => setShowTrackingDialog(false)} />
        )}
        <WormholeSignaturesDialog visible={showWormholeList} onHide={() => setShowWormholeList(false)} />
        <JumpPlanner
          visible={jumpPlannerState.visible}
          initialSystem={jumpPlannerState.initialSystem}
          onHide={handleHideJumpPlanner}
        />

        {hasOldSettings && <OldSettingsDialog />}
        <MapKillsNotifications />
      </Layout>
    </div>
  );
};
