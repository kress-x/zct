# Spec Delta

## ADDED Requirements

### Requirement: Field writes keep the fields beside them
After an assignment to a field of a struct in memory, such as `self.len += 1` through a pointer `self`, zct SHALL still know the values of the struct's other integer fields and the lengths of its other slice fields. It SHALL know nothing more about the field that was written than the value it was given.

#### Scenario: Length beside a buffer
- **WHEN** `self.len < self.buf.len` holds, the code runs `self.len += 1`, and then claims `self.len <= self.buf.len`
- **THEN** zct proves it

#### Scenario: Step too large
- **WHEN** the same code runs `self.len += 2`
- **THEN** zct reports the claim, with values that break it

#### Scenario: The slice itself is replaced
- **WHEN** the code assigns `self.buf` a slice of unknown length and then reads `self.buf[self.len]`
- **THEN** zct reports the index as out of bounds
