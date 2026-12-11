// Modified by Herndon Dryhurst Studio for T3RM1NAT0R in 2026.
import {magentaTheme} from '@magenta-rt/common';
import {createTheme} from '@mui/material/styles';

export const a2aTheme = createTheme(magentaTheme, {
  components: {
    MuiTooltip: {
      defaultProps: {
        slotProps: {
          popper: {
            popperOptions: {
              modifiers: [{name: 'offset', options: {offset: [0, -2]}}],
            },
          },
        },
      },
      styleOverrides: {
        tooltip: {
          backgroundColor: 'var(--tooltip-bg, #e6e9e4)',
          color: '#193821',fontSize:'13px',boxShadow:'var(--rim)',
          maxWidth: 'var(--tooltip-max-width, 300px)',
          // The shared theme's 10px 12px, overridable per tooltip.
          padding: 'var(--tooltip-pad-y, 10px) var(--tooltip-pad-x, 12px)',
          WebkitFontSmoothing: 'antialiased',
        },
        arrow: {color: 'var(--tooltip-bg, #e6e9e4)'},
      },
    },
  },
});
