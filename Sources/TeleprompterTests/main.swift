import TeleprompterCore

// Test registry. Each task adds its suite call before finishTests().
configTests()
recorderStatusTests()
liveFrameTests()
wlkMessageTests()
trackTranscriptTests()
timelineTests()
obsidianVaultsTests()
contextStoreTests()
vaultSearchTests()
await liveTranscriberTests()
await liveTranscriberRobustnessTests()
await wlkServiceTests()
await audioSubscriberTests()
await recorderControlTests()
await integrationTests()
finishTests()
