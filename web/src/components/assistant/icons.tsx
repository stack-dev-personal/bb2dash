/**
 * The bubble's glyphs (Phase 33, brief 133): Phosphor, regular weight, on the
 * 256 grid, inline SVG on currentColor, as the shell's own icons are
 * (`components/shell/icons.tsx`).
 *
 * Paths copied verbatim from Phosphor Icons (MIT, Copyright (c) 2023 Phosphor
 * Icons): https://github.com/phosphor-icons/core, `assets/regular/`
 * `chat-circle.svg`, `arrow-square-out.svg` and `plus.svg`.
 */

export function ChatCircleIcon() {
  return (
    <svg viewBox="0 0 256 256" aria-hidden="true">
      <path d="M128,24A104,104,0,0,0,36.18,176.88L24.83,210.93a16,16,0,0,0,20.24,20.24l34.05-11.35A104,104,0,1,0,128,24Zm0,192a87.87,87.87,0,0,1-44.06-11.81,8,8,0,0,0-6.54-.67L40,216,52.47,178.6a8,8,0,0,0-.66-6.54A88,88,0,1,1,128,216Z" />
    </svg>
  );
}

export function ArrowSquareOutIcon() {
  return (
    <svg viewBox="0 0 256 256" aria-hidden="true">
      <path d="M224,104a8,8,0,0,1-16,0V59.32l-66.33,66.34a8,8,0,0,1-11.32-11.32L196.68,48H152a8,8,0,0,1,0-16h64a8,8,0,0,1,8,8Zm-40,24a8,8,0,0,0-8,8v72H48V80h72a8,8,0,0,0,0-16H48A16,16,0,0,0,32,80V208a16,16,0,0,0,16,16H176a16,16,0,0,0,16-16V136A8,8,0,0,0,184,128Z" />
    </svg>
  );
}

export function PlusIcon() {
  return (
    <svg viewBox="0 0 256 256" aria-hidden="true">
      <path d="M224,128a8,8,0,0,1-8,8H136v80a8,8,0,0,1-16,0V136H40a8,8,0,0,1,0-16h80V40a8,8,0,0,1,16,0v80h80A8,8,0,0,1,224,128Z" />
    </svg>
  );
}
