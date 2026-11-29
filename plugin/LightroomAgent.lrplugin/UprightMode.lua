local UprightMode = { KEY = "PerspectiveUpright", OFF = 0, GUIDED = 5 }

function UprightMode.isGuided(settings) return settings[UprightMode.KEY] == UprightMode.GUIDED end

return UprightMode
