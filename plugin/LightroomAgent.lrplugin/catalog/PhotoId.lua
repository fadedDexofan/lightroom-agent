local PhotoId = {}

function PhotoId.of(photo) return photo and tostring(photo.localIdentifier) end

return PhotoId
