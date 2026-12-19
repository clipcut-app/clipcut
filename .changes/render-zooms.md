---
kind: added
---
The compositor draws zooms: `CompositionPlan` builds the project's `ZoomCamera` once, and `plan.view(atOutput:)` gives the part of the recording shown at an output time. A zoom happens inside the recording's rounded rectangle, so the background, padding, corners and shadow stay where they are.
