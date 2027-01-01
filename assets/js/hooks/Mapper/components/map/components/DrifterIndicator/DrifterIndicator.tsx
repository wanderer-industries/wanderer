import { useMemo } from 'react';
import clsx from 'clsx';
import { DrifterIcon } from '@/hooks/Mapper/icons';
import { DrifterPresence } from '@/hooks/Mapper/utils/labelsManager.ts';
import { TooltipPosition, WdTooltipWrapper } from '@/hooks/Mapper/components/ui-kit';
import classes from './DrifterIndicator.module.scss';

interface DrifterIndicatorProps {
  drifters: DrifterPresence;
  driftersUpdatedAt?: string | null;
  showTooltip?: boolean;
  className?: string;
  iconClassName?: string;
  badgeClassName?: string;
}

export const DrifterIndicator = ({
  drifters,
  driftersUpdatedAt,
  showTooltip = true,
  className,
  iconClassName,
  badgeClassName,
}: DrifterIndicatorProps) => {
  const label = drifters === 'multiple' ? 'Multiple drifters in system' : 'Drifter in system (1)';

  const formattedDate = useMemo(() => {
    if (!driftersUpdatedAt) {
      return null;
    }

    const parsed = new Date(driftersUpdatedAt);
    return Number.isNaN(parsed.getTime()) ? null : parsed.toLocaleString();
  }, [driftersUpdatedAt]);

  const tooltipContent = useMemo(() => {
    if (!formattedDate) {
      return label;
    }

    return (
      <div className="flex flex-col gap-0.5 whitespace-nowrap">
        <span>{label}</span>
        <span className="text-stone-400 text-[0.6875rem]">Set: {formattedDate}</span>
      </div>
    );
  }, [formattedDate, label]);

  const content = (
    <span
      className={clsx(classes.DrifterContent, className)}
      {...(showTooltip ? { role: 'img', 'aria-label': label } : { 'aria-hidden': true })}
    >
      <DrifterIcon className={clsx(classes.DrifterIcon, iconClassName)} />
      {drifters === 'multiple' && (
        <span className={clsx(classes.MultipleBadge, badgeClassName)} aria-hidden="true">
          +
        </span>
      )}
    </span>
  );

  if (!showTooltip) {
    return content;
  }

  return (
    <WdTooltipWrapper className={classes.DrifterIndicator} position={TooltipPosition.top} content={tooltipContent}>
      {content}
    </WdTooltipWrapper>
  );
};
