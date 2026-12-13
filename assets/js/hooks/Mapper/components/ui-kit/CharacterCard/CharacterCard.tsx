import {
  TooltipPosition,
  WdEveEntityPortrait,
  WdEveEntityPortraitSize,
  WdEveEntityPortraitType,
  WdImgButton,
  WdTooltipWrapper,
} from '@/hooks/Mapper/components/ui-kit';
import { SystemView } from '@/hooks/Mapper/components/ui-kit/SystemView';
import { emitMapEvent } from '@/hooks/Mapper/events';
import { isDocked } from '@/hooks/Mapper/helpers/isDocked.ts';
import { CharacterTypeRaw, WithIsOwnCharacter } from '@/hooks/Mapper/types';
import { WithClassName } from '@/hooks/Mapper/types/common.ts';
import { Commands } from '@/hooks/Mapper/types/mapHandlers';
import clsx from 'clsx';
import { useCallback } from 'react';
import classes from './CharacterCard.module.scss';
import { ZKB_ICON } from '@/hooks/Mapper/icons';
import { charEveWhoLink, charZKBLink } from '@/hooks/Mapper/helpers/linkHelpers.ts';
import { WdCharStateWrapper } from '../../characters/components';

export type CharacterCardProps = {
  compact?: boolean;
  showSystem?: boolean;
  showTicker?: boolean;
  showShip?: boolean;
  showShipName?: boolean;
  useSystemsCache?: boolean;
  showCorporationLogo?: boolean;
  showAllyLogo?: boolean;
  showAllyLogoPlaceholder?: boolean;
  simpleMode?: boolean;
  isExpired?: boolean;
  isMain?: boolean;
  isFollowing?: boolean;
} & WithIsOwnCharacter &
  WithClassName;

type CharacterCardInnerProps = CharacterCardProps & CharacterTypeRaw;

const SHIP_NAME_RX = /u'|'/g;
export const getShipName = (name: string) => {
  return name
    .replace(SHIP_NAME_RX, '')
    .replace(/\\u([\dA-Fa-f]{4})/g, (_, grp) => String.fromCharCode(parseInt(grp, 16)))
    .replace(/\\x([\dA-Fa-f]{2})/g, (_, grp) => String.fromCharCode(parseInt(grp, 16)));
};

export const CharacterCard = ({
  simpleMode,
  compact = false,
  isOwn,
  showSystem,
  showShip,
  showShipName,
  showCorporationLogo,
  showAllyLogo,
  showAllyLogoPlaceholder,
  showTicker,
  useSystemsCache,
  className,
  isExpired,
  isMain,
  isFollowing,

  ...char
}: CharacterCardInnerProps) => {
  const handleSelect = useCallback(() => {
    emitMapEvent({
      name: Commands.centerSystem,
      data: char?.location?.solar_system_id?.toString(),
    });
  }, [char]);

  const shipNameText = char.ship?.ship_name ? getShipName(char.ship.ship_name) : '';
  const tickerText = char.alliance_id ? char.alliance_ticker : char.corporation_ticker;
  const shipType = char.ship?.ship_type_info?.name;
  const locationShown = showSystem && char.location?.solar_system_id;

  const handleOpenZKB = useCallback(() => window.open(charZKBLink(char.eve_id), '_blank'), [char]);
  const handleOpenEveWho = useCallback(() => window.open(charEveWhoLink(char.eve_id), '_blank'), [char]);

  // INFO: Simple mode show only name and icon of ally/corp. By default it compact view
  if (simpleMode) {
    return (
      <div className={clsx('text-xs box-border', className)} onClick={handleSelect}>
        <div className="flex items-center gap-1 relative">
          <WdEveEntityPortrait eveId={char.eve_id} size={WdEveEntityPortraitSize.w18} />

          {!char.alliance_id && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.corporation_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.corporation}
                eveId={char.corporation_id?.toString()}
                size={WdEveEntityPortraitSize.w18}
              />
            </WdTooltipWrapper>
          )}

          {char.alliance_id && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.alliance_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.alliance}
                eveId={char.alliance_id?.toString()}
                size={WdEveEntityPortraitSize.w18}
              />
            </WdTooltipWrapper>
          )}

          <div className="flex overflow-hidden text-left">
            <div className="flex">
              <span
                className={clsx(
                  'overflow-hidden text-ellipsis whitespace-nowrap',
                  isOwn ? 'text-orange-400' : 'text-gray-200',
                )}
                title={char.name}
              >
                {char.name}
              </span>
              {showTicker && <span className="flex-shrink-0 text-gray-400 ml-1">[{tickerText}]</span>}
            </div>
          </div>
        </div>
      </div>
    );
  }

  if (compact) {
    return (
      <div className={clsx('text-xs box-border w-full', className)} onClick={handleSelect}>
        <div className="w-full flex items-center gap-1 relative">
          <WdEveEntityPortrait eveId={char.eve_id} size={WdEveEntityPortraitSize.w18} />

          {showCorporationLogo && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.corporation_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.corporation}
                eveId={char.corporation_id?.toString()}
                size={WdEveEntityPortraitSize.w18}
              />
            </WdTooltipWrapper>
          )}

          {showAllyLogo && char.alliance_id && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.alliance_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.alliance}
                eveId={char.alliance_id?.toString()}
                size={WdEveEntityPortraitSize.w18}
              />
            </WdTooltipWrapper>
          )}

          {isDocked(char.location) && <span className={classes.Docked} />}
          <div className="flex flex-grow-[2] overflow-hidden text-left w-[3.125rem]">
            <div className="flex min-w-0">
              <span
                className={clsx(
                  'overflow-hidden text-ellipsis whitespace-nowrap',
                  isOwn ? 'text-orange-400' : 'text-gray-200',
                )}
                title={char.name}
              >
                {char.name}
              </span>
              {showTicker && <span className="flex-shrink-0 text-gray-400 ml-1">[{tickerText}]</span>}
            </div>
          </div>

          {showShip && shipType && (
            <>
              {!showShipName && (
                <div
                  className="text-gray-300 overflow-hidden text-ellipsis whitespace-nowrap flex-shrink-0"
                  style={{ maxWidth: '120px' }}
                  title={shipType}
                >
                  {shipType}
                </div>
              )}
              {showShipName && (
                <div className="flex flex-grow-[1] justify-end w-[3.125rem]">
                  <div className="min-w-0">
                    <div
                      className="text-gray-300 overflow-hidden text-ellipsis whitespace-nowrap flex-shrink-0"
                      style={{ maxWidth: '120px' }}
                      title={shipNameText}
                    >
                      {shipNameText}
                    </div>
                  </div>
                </div>
              )}
              {char.ship && (
                <WdTooltipWrapper position={TooltipPosition.top} content={char.ship.ship_type_info?.name}>
                  <WdEveEntityPortrait
                    type={WdEveEntityPortraitType.ship}
                    eveId={char.ship.ship_type_id?.toString()}
                    size={WdEveEntityPortraitSize.w18}
                  />
                </WdTooltipWrapper>
              )}
            </>
          )}
        </div>
      </div>
    );
  }

  return (
    <div className={clsx('w-full text-xs box-border')} onClick={handleSelect}>
      <div className="w-full flex items-center gap-2">
        <div className="flex items-center gap-1">
          <WdCharStateWrapper
            eve_id={char.eve_id}
            location={char.location}
            isExpired={isExpired}
            isOnline={char.online}
            isMain={isMain}
            isFollowing={isFollowing}
          >
            <WdEveEntityPortrait
              eveId={char.eve_id}
              size={WdEveEntityPortraitSize.w33}
              className={clsx({
                ['border-red-600/50']: isExpired,
              })}
            />
          </WdCharStateWrapper>

          {showCorporationLogo && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.corporation_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.corporation}
                eveId={char.corporation_id?.toString()}
                size={WdEveEntityPortraitSize.w33}
              />
            </WdTooltipWrapper>
          )}

          {showAllyLogo && char.alliance_id && (
            <WdTooltipWrapper position={TooltipPosition.top} content={char.alliance_name}>
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.alliance}
                eveId={char.alliance_id?.toString()}
                size={WdEveEntityPortraitSize.w33}
              />
            </WdTooltipWrapper>
          )}

          {showAllyLogo && showAllyLogoPlaceholder && !char.alliance_id && (
            <WdTooltipWrapper position={TooltipPosition.top} content="No alliance">
              <span
                className={clsx(
                  'min-w-[2.0625rem] min-h-[2.0625rem] w-[2.0625rem] h-[2.0625rem]',
                  'flex transition-[border-color,opacity] duration-250 rounded-none',
                  'wd-bg-default',
                )}
              />
            </WdTooltipWrapper>
          )}
        </div>

        <div className="flex flex-col flex-grow overflow-hidden  w-[3.125rem]">
          <div className="flex min-w-0">
            <span
              className={clsx(
                'overflow-hidden text-ellipsis whitespace-nowrap',
                isOwn ? 'text-orange-400' : 'text-gray-200',
              )}
            >
              {char.name}
            </span>
            {showTicker && <span className="flex-shrink-0 text-gray-400 ml-1">[{tickerText}]</span>}

            <div className={clsx('flex gap-1 items-center h-full ml-[0.375rem]')}>
              <WdImgButton
                width={16}
                height={16}
                tooltip={{ position: TooltipPosition.top, content: 'Open zkillboard' }}
                source={ZKB_ICON}
                onClick={handleOpenZKB}
                className="min-w-[1rem]"
              />
              <WdImgButton
                tooltip={{ position: TooltipPosition.top, content: 'Open Eve Who' }}
                className={clsx('pi pi-user', '!text-[0.75rem] relative top-[-0.0625rem]')}
                onClick={handleOpenEveWho}
              />
            </div>
          </div>

          {locationShown ? (
            <div className="text-gray-300 text-xs overflow-hidden text-ellipsis whitespace-nowrap">
              <SystemView
                systemId={char?.location?.solar_system_id?.toString() || ''}
                useSystemsCache={useSystemsCache}
              />
            </div>
          ) : (
            shipNameText && (
              <div className="text-gray-300 text-xs overflow-hidden text-ellipsis whitespace-nowrap">
                {shipNameText}
              </div>
            )
          )}
        </div>
        {showShip && shipType && (
          <>
            <div className="flex flex-col flex-shrink-0 items-end self-start">
              <div
                className="text-gray-300 overflow-hidden text-ellipsis whitespace-nowrap max-w-[12.5rem]"
                title={shipType}
              >
                {shipType}
              </div>
              <div
                className="flex justify-end text-stone-500 overflow-hidden text-ellipsis whitespace-nowrap max-w-[12.5rem]"
                title={shipNameText}
              >
                {shipNameText}
              </div>
            </div>

            {char.ship && (
              <WdEveEntityPortrait
                type={WdEveEntityPortraitType.ship}
                eveId={char.ship.ship_type_id?.toString()}
                size={WdEveEntityPortraitSize.w33}
              />
            )}
          </>
        )}
      </div>
    </div>
  );
};
