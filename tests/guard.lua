-- Tests that delete tracks or regenerate the open timeline: refuse to run
-- anywhere but the throwaway test project.
return function(resolve)
  local project = resolve:GetProjectManager():GetCurrentProject()
  local name = project and project:GetName()
  if name ~= "davinci-captions-test" then
    print("REFUSING: this test deletes tracks on the open timeline. Open the davinci-captions-test project first (open now: " .. tostring(name) .. ").")
    os.exit(1)
  end
end
