import TeleprompterCore

// Test registry. Each task adds its suite call before finishTests().
configTests()
liveFrameTests()
wlkMessageTests()
trackTranscriptTests()
timelineTests()
await liveTranscriberTests()
await liveTranscriberRobustnessTests()
await wlkServiceTests()
await audioSubscriberTests()
await integrationTests()
finishTests()
