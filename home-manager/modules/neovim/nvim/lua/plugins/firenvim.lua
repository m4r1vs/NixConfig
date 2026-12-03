--- Use neovim in the Browser to edit textfields and input fields
return {
  "glacambre/firenvim",
  -- Its build step installs native-messaging manifests into the browsers
  cond = require("nixconfig").full,
  build = ":call firenvim#install(0)"
}
