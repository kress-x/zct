# Design

## Context

See proposal.md for the reason and `evidence/README.md` for the programs that pass today. A flow has cells for variables, their fields and what pointers point at. What goes into an item is `store`, which drops the resource without a word.

## Goals / Non-Goals

**Goals:**
- zct reports the bug in each program of `evidence/`, and nothing in `itemsRight`.
- At most 10 false alarms in a random sample of 30 of the new errors on the six projects.

**Non-Goals:**
- Items one by one. The items of a container share one state, so `gpa.free(list.items[0])` ends the memory of none. Such code gets an ownership gap, not an error.
- Containers of the project's own, beyond what `quiet-ownership` works out from their source.

## Decisions

### D1: One cell for all items (Claude's call)

A container gets a child cell `[]`, next to the `*` of a pointer. A stored resource joins it, so the cell may hold several, and the analysis already unites states that way. The items are owned, borrowed or ended together.

- Over a number for each item: indexes are values that only the translation knows, and nearly all code treats its items alike.

### D2: Which loops end the items (Claude's call)

A `for` over the whole of `list.items`, or a `while` over a map's iterator, without `break`, whose body uses up the capture on every path. That is a question about the body's flow, which the analysis can already answer.

### D3: Fields that lose their value come last (Claude's call)

Code that starts an object field by field looks the same as code that forgets the old value. ⚠️ How often is unknown, so task 3.1 measures it before the rule is built.

## Risks / Trade-offs

- [Items of two kinds in one list, some owned and some not] → An ownership gap with a note, since neither answer would be right.
- [Fields that lose their value give many false alarms] → If over a third of 30 are false, the rule stays out, and Chris hears why.
- [More time] → At most 1.2 times the instructions before this change on each of the six projects.

## Provisional names

- The change `own-items`.
