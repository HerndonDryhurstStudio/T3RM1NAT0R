// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import reflection from './assets/Producer Reflection.png?inline';

// A single static reflection spans the entire chassis. The displays tint
// the underlying surface without repeating the silhouette at panel edges.
export function Faceplate() {
  return (
    <div className="metal-sheet" aria-hidden="true">
      <img src={reflection} draggable={false} alt="" />
    </div>
  );
}
