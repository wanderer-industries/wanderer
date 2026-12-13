import { SvgIconProps, SvgIconWrapper } from '@/hooks/Mapper/components/ui-kit/SvgIconWrapper.tsx';

export const DrifterIcon = (props: SvgIconProps) => (
  <SvgIconWrapper width={16} height={16} viewBox="0 0 16 16" aria-hidden="true" {...props}>
    <path
      d="M8 1.8L13.2 6.4V13.8L8 9.2L2.8 13.8V6.4Z"
      fill="#7c0a0a"
      stroke="#ef2e2e"
      strokeWidth="1.3"
      strokeLinejoin="miter"
    />
  </SvgIconWrapper>
);
