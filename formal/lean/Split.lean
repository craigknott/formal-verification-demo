def splitCents (total parts : Nat) : List Nat :=
  (List.range parts).map (fun i => total / parts + if i < total % parts then 1 else 0)

theorem splitCents_length (total parts : Nat) : (splitCents total parts).length = parts := by
  simp [splitCents]

theorem sum_base_plus_remainder (q r n : Nat) :
    ((List.range n).map (fun i => q + if i < r then 1 else 0)).sum = n * q + min r n := by
  induction n with
  | zero => simp
  | succ k ih =>
    rw [List.range_succ, List.map_append, List.sum_append, ih]
    simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_mul, Nat.one_mul]
    split <;> omega

theorem splitCents_sum (total parts : Nat) (h : 0 < parts) :
    (splitCents total parts).sum = total := by
  have hr : total % parts < parts := Nat.mod_lt total h
  rw [splitCents, sum_base_plus_remainder, Nat.min_eq_left (Nat.le_of_lt hr)]
  exact Nat.div_add_mod total parts

theorem splitCents_fair (total parts : Nat) :
    ∀ a ∈ splitCents total parts, ∀ b ∈ splitCents total parts, a ≤ b + 1 := by
  intro a ha b hb
  simp only [splitCents, List.mem_map, List.mem_range] at ha hb
  obtain ⟨i, _, rfl⟩ := ha
  obtain ⟨j, _, rfl⟩ := hb
  split <;> split <;> omega

example : 0 < 3 ∧ splitCents 1000 3 = [334, 333, 333] := ⟨by decide, by decide⟩

#print axioms splitCents_length
#print axioms sum_base_plus_remainder
#print axioms splitCents_sum
#print axioms splitCents_fair
