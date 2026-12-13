import { SystemViewStandalone, TooltipPosition, WHClassView } from '@/hooks/Mapper/components/ui-kit';
import { MassState, SignatureGroup, SystemSignature, TimeStatus } from '@/hooks/Mapper/types';
import { PrimeIcons } from 'primereact/api';

import { renderDestinationType } from '@/hooks/Mapper/components/mapRootContent/components/SignatureSettings/components/SignatureDestinationTypeSelect';
import { WdTooltipWrapper } from '@/hooks/Mapper/components/ui-kit/WdTooltipWrapper';

import { MULTI_DEST_WHS, ALL_DEST_TYPES_MAP } from '@/hooks/Mapper/constants.ts';
import { parseSignatureCustomInfo } from '@/hooks/Mapper/helpers/parseSignatureCustomInfo.ts';
import clsx from 'clsx';
import { renderName } from './renderName.tsx';

export const renderInfoColumn = (row: SystemSignature) => {
  if (!row.group || row.group === SignatureGroup.Wormhole) {
    const customInfo = parseSignatureCustomInfo(row.custom_info);

    const destTypeOption = customInfo.destType ? ALL_DEST_TYPES_MAP[customInfo.destType] : null;

    return (
      <div className="flex justify-start items-center gap-[4px]">
        {row.temporary_name && <span className={clsx('text-[0.75rem]')}>{row.temporary_name}</span>}

        {customInfo.time_status === TimeStatus._1h && (
          <WdTooltipWrapper offset={5} position={TooltipPosition.bottom} content="Signature marked as EOL">
            <div className="pi pi-clock text-red-400 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {customInfo.time_status === TimeStatus._4h && (
          <WdTooltipWrapper offset={5} position={TooltipPosition.bottom} content="Signature marked as 4H EOL">
            <div className="pi pi-clock text-fuchsia-400 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {customInfo.time_status === TimeStatus._4h30m && (
          <WdTooltipWrapper offset={5} position={TooltipPosition.bottom} content="Signature marked as 4.5H EOL">
            <div className="pi pi-clock text-indigo-300 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {customInfo.isCrit && (
          <WdTooltipWrapper offset={5} position={TooltipPosition.bottom} content="Signature marked as Crit">
            <div className="pi pi-clock text-fuchsia-400 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {customInfo.mass_status === MassState.half && (
          <WdTooltipWrapper offset={5} position={TooltipPosition.bottom} content="Signature marked as Half mass">
            <div className="pi pi-exclamation-triangle text-orange-300 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {customInfo.mass_status === MassState.verge && (
          <WdTooltipWrapper
            offset={5}
            position={TooltipPosition.bottom}
            content="Signature marked as Verge of collapse"
          >
            <div className="pi pi-exclamation-triangle text-red-400 text-[0.6875rem] mr-[2px]"></div>
          </WdTooltipWrapper>
        )}

        {row.type && (
          <WHClassView
            className="text-[0.6875rem]"
            classNameWh="!text-[0.6875rem] !font-bold"
            hideWhClass={!!destTypeOption || !!row.linked_system}
            whClassName={row.type}
            noOffset
            useShortTitle
          />
        )}

        {!row.linked_system &&
          MULTI_DEST_WHS.includes(row.type) &&
          destTypeOption &&
          renderDestinationType(destTypeOption)}

        {row.linked_system && (
          <>
            <span title={row.linked_system?.solar_system_name}>
              <SystemViewStandalone
                className={clsx('select-none text-center cursor-context-menu')}
                hideRegion
                {...row.linked_system}
              />
            </span>
          </>
        )}
        {row.description && (
          <WdTooltipWrapper content={row.description}>
            <span className={clsx(PrimeIcons.EXCLAMATION_CIRCLE, 'text-[0.75rem]')}></span>
          </WdTooltipWrapper>
        )}
      </div>
    );
  }

  return (
    <div className="flex gap-1 items-center">
      {renderName(row)}{' '}
      {row.description && (
        <WdTooltipWrapper content={row.description}>
          <span className={clsx(PrimeIcons.EXCLAMATION_CIRCLE, 'text-[0.75rem]')}></span>
        </WdTooltipWrapper>
      )}
    </div>
  );
};
