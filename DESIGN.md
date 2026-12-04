# Daylist

Daylist shows what needs attention on a Mac, from a full window or a small menu bar panel. Both surfaces share the same list selection, task order and source identity.

## Visual references

My day borrows Linear’s compact rows, quiet separators and keyboard affordances. Use the system sans, semibold page headings and a single line of supporting text beneath a task. Expand the title to read the whole request. [Linear reference](https://github.com/VoltAgent/awesome-design-md/blob/main/design-md/linear.app/DESIGN.md)

Airbnb informs the white canvas, warm sidebar, coral primary action and rounded list switcher. Give the date and app marks room around them. Keep the list itself flat so several tasks are visible together. [Airbnb reference](https://github.com/VoltAgent/awesome-design-md/blob/main/design-md/airbnb/DESIGN.md)

## Native components

| Component | Treatment |
| --- | --- |
| Surfaces | White content and a warm off-white sidebar in light mode. Charcoal content, with lighter navigation and panels, in dark mode. |
| Actions and focus | Coral for Refresh and the selected Personal, Work or custom list. Use a deeper coral with white type in light mode and a lighter coral with dark type in dark mode. The search field gets an indigo keyboard focus border. |
| Task lists | Group open tasks by priority. Pair each heading with a symbol and count. Keep completion, the source link and the actions menu independently accessible. |
| Completion | Save on click and offer Undo for six seconds in the window and menu bar. Pop the checkmark and scatter a few coral sparks before the row fades away. With Reduce Motion, remove the row immediately. |
| Connections | Show the source symbol and name, connection status and inclusion switch on one row. Expand to set list assignments and inspect scan progress. |
| Shape and spacing | Use 8-point corners on compact controls, 14-point corners on grouped surfaces, and capsules on the list switch and primary buttons. Leave 32 points at each side of the main reading area. |

Colors, button styles, source artwork and spacing live in [DesignSystem.swift](Sources/Daylist/DesignSystem.swift).
