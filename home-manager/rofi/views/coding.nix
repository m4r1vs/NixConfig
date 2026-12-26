{
  actions,
  computerSearch,
  states,
  ...
}: {
  coding = {
    role = "tertiary";
    glyph = "󰅴";
    placeholder = "Search coding sessions…";
    count = false;
    status = true;
    hintBelow = true;
    rasi = computerSearch + states {};
  };
  coding-actions = actions {
    place = "coding";
    glyph = "󰅴";
    placeholder = "Session action…";
  };
}
