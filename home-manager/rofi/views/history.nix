{
  actions,
  computerSearch,
  states,
  ...
}: {
  history = {
    role = "tertiary";
    glyph = "󰍡";
    placeholder = "Search conversations…";
    hintBelow = true;
    rasi = computerSearch + states {};
  };
  history-actions = actions {
    place = "history";
    glyph = "󰍡";
    placeholder = "Conversation action…";
  };
}
