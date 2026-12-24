# Detailed comparison of reSpeaker Clip and Anker D3200

> Both recorders were tested in one room using the same speaker and the same corpus of 20 Chinese sentences, 20 English sentences and 10 digit sequences at four distances (0.5, 1, 2 and 3 m).
> The speech recognition engine was Alibaba Cloud DashScope Fun-ASR-Realtime.

## 1. File properties

| Property | Anker D3200 | reSpeaker Clip |
|------|-----------------|---------------|
| Encoding | Opus 48 kHz stereo (nearly identical channels) | Opus 48 kHz mono |
| File size | 9,504 KB | 6,178 KB |
| Bit rate | About 64.8 kbps | About 42.1 kbps |
| Recording time | 19:33 (1173 s) | 19:32 (1172 s) |
| Channels | 2 (L/R correlation of 0.986) | 1 |
| Encoding efficiency | Baseline | **35% smaller** |

## 2. Signal analysis

### 2.1 Signal-to-noise ratio in dB (higher is better)

| Distance | Chinese | | | English | | | Digits | | |
|------|------|------|------|------|------|------|------|------|------|
| | Anker | Clip | Difference | Anker | Clip | Difference | Anker | Clip | Difference |
| 0.5m | 13.5 | 31.5 | +18.0 | 15.2 | 23.9 | +8.7 | 10.5 | 21.0 | +10.5 |
| 1m | 9.3 | 18.9 | +9.6 | 10.8 | 23.0 | +12.2 | 9.3 | 18.8 | +9.5 |
| 2m | 7.9 | 20.2 | +12.3 | 9.0 | 19.5 | +10.5 | 8.0 | 20.8 | +12.8 |
| 3m | 6.0 | 17.1 | +11.1 | 6.4 | 17.3 | +10.9 | 7.5 | 28.6 | +21.1 |

### 2.2 Noise floor in dB (lower is better)

| Distance | Anker (mean) | Clip (mean) | Difference |
|------|-----------|-----------|------|
| 0.5m | 46.5 | 38.2 | -8.4 |
| 1m | 48.4 | 43.8 | -4.6 |
| 2m | 48.5 | 44.3 | -4.2 |
| 3m | 48.4 | 42.9 | -5.5 |

### 2.3 Dynamic range in dB (higher is better)

| Distance | Anker | Clip | Difference |
|------|------|------|------|
| 0.5m | 32.9 | 51.6 | +18.7 |
| 1m | 30.7 | 46.5 | +15.8 |
| 2m | 27.0 | 44.1 | +17.1 |
| 3m | 28.3 | 43.9 | +15.6 |

### 2.4 Effective bandwidth in Hz

| Distance | Anker | Clip |
|------|------|------|
| 0.5m | 5704 | 5843 |
| 1m | 5409 | 7555 |
| 2m | 6086 | 7207 |
| 3m | 3929 | 5515 |

## 3. Chinese speech recognition

The reference corpus contains 20 standard Chinese sentences covering everyday conversation, technology, news and other topics. CER is the character error rate.

### 3.1 0.5 m Chinese speech

**CER** Anker 14.0% (45 errors in 321 characters) | Clip 11.5% (37 errors in 321 characters)

**Anker transcript**

> 你。今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析。

*The service recognized 19 sentences and billed 128 seconds.*

**Clip transcript**

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。

*The service recognized 18 sentences and billed 125 seconds.*

**Sentence comparison**

| # | Reference | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 今天天气很好，我们去公园散步吧。 | ✓  | ✓  |
| 2 | 明天早上八点开会，请准时到场。 | ✓  | ✓  |
| 3 | 这个项目的预算已经超过了原定计划。 | ✓  | ✓  |
| 4 | 人工智能技术正在改变我们的生活方式。 | ✓  | ✓  |
| 5 | 请把窗户打开，房间太闷了。 | ✓  | ✓  |
| 6 | 他每天晚上都会看一个小时的书。 | ✓  | ✓  |
| 7 | 这道菜的口味偏辣，不太适合老人和小孩。 | ✓  | ✓  |
| 8 | 会议结束后，我们需要整理一份详细的报告。 | ✓  | ✓  |
| 9 | 上周末我去了一趟上海，参观了几家博物馆。 | ✓  | ✓  |
| 10 | 春天的风景最美，到处都是鲜花和绿树。 | ✓  | ✓  |
| 11 | 老师建议我们先复习基础知识，再做练习题。 | ✓  | ✓  |
| 12 | 火车站离这里不远，走路大概十五分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 |
| 13 | 服务员问我们要不要加点辣椒油。 | ✓  | ✓  |
| 14 | 我们的产品具有高质量和优秀的性能。 | ✓  | ✓  |
| 15 | 这部电影的剧情很精彩，值得推荐给大家。 | ✓  | ✓  |
| 16 | 他是一位非常出色的工程师，解决了很多难题... | ✓  | ✓  |
| 17 | 夏天的时候，孩子们喜欢去河边游泳。 | ✓  | ✓  |
| 18 | 这篇文章的重点是分析数据趋势和规律。 | ✗ → 这篇文章的重点是分析。 | ✓  |
| 19 | 每年春节，全家人都会聚在一起吃年夜饭。 | ✗  | ✗  |
| 20 | 新款手机的功能越来越强大，价格也很合理。 | ✗  | ✗  |

### 3.2 1 m Chinese speech

**CER** Anker 6.5% (21 errors in 321 characters) | Clip 4.4% (14 errors in 321 characters)

**Anker transcript**

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都汇聚在一起吃年夜饭。

*The service recognized 19 sentences and billed 128 seconds.*

**Clip transcript**

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能。

*The service recognized 20 sentences and billed 128 seconds.*

**Sentence comparison**

| # | Reference | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 今天天气很好，我们去公园散步吧。 | ✓  | ✓  |
| 2 | 明天早上八点开会，请准时到场。 | ✓  | ✓  |
| 3 | 这个项目的预算已经超过了原定计划。 | ✓  | ✓  |
| 4 | 人工智能技术正在改变我们的生活方式。 | ✓  | ✓  |
| 5 | 请把窗户打开，房间太闷了。 | ✓  | ✓  |
| 6 | 他每天晚上都会看一个小时的书。 | ✓  | ✓  |
| 7 | 这道菜的口味偏辣，不太适合老人和小孩。 | ✓  | ✓  |
| 8 | 会议结束后，我们需要整理一份详细的报告。 | ✓  | ✓  |
| 9 | 上周末我去了一趟上海，参观了几家博物馆。 | ✓  | ✓  |
| 10 | 春天的风景最美，到处都是鲜花和绿树。 | ✓  | ✓  |
| 11 | 老师建议我们先复习基础知识，再做练习题。 | ✓  | ✓  |
| 12 | 火车站离这里不远，走路大概十五分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 |
| 13 | 服务员问我们要不要加点辣椒油。 | ✓  | ✓  |
| 14 | 我们的产品具有高质量和优秀的性能。 | ✓  | ✓  |
| 15 | 这部电影的剧情很精彩，值得推荐给大家。 | ✓  | ✓  |
| 16 | 他是一位非常出色的工程师，解决了很多难题... | ✓  | ✓  |
| 17 | 夏天的时候，孩子们喜欢去河边游泳。 | ✓  | ✓  |
| 18 | 这篇文章的重点是分析数据趋势和规律。 | ✓  | ✓  |
| 19 | 每年春节，全家人都会聚在一起吃年夜饭。 | ✗ → 每年春节，全家人都汇聚在一起吃年夜饭。 | ✗ → 每年春节，全家人都汇聚在一起吃年夜饭。 |
| 20 | 新款手机的功能越来越强大，价格也很合理。 | ✗  | ✗  |

### 3.3 2 m Chinese speech

**CER** Anker 4.7% (15 errors in 321 characters) | Clip 16.5% (53 errors in 321 characters)

**Anker transcript**

> 我们去公园散步吧！明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣酱。我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很。

*The service recognized 20 sentences and billed 125 seconds.*

**Clip transcript**

> 明天早上8点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油。我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。The Birch Canyon slid on the smooth plants. 

*The service recognized 20 sentences and billed 128 seconds.*

**Sentence comparison**

| # | Reference | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 今天天气很好，我们去公园散步吧。 | ✗  | ✗  |
| 2 | 明天早上八点开会，请准时到场。 | ✓  | ✗ → 明天早上8点开会，请准时到场。 |
| 3 | 这个项目的预算已经超过了原定计划。 | ✓  | ✓  |
| 4 | 人工智能技术正在改变我们的生活方式。 | ✓  | ✓  |
| 5 | 请把窗户打开，房间太闷了。 | ✓  | ✓  |
| 6 | 他每天晚上都会看一个小时的书。 | ✗ → 他每天晚上都会看一个小。 | ✓  |
| 7 | 这道菜的口味偏辣，不太适合老人和小孩。 | ✓  | ✓  |
| 8 | 会议结束后，我们需要整理一份详细的报告。 | ✓  | ✓  |
| 9 | 上周末我去了一趟上海，参观了几家博物馆。 | ✓  | ✓  |
| 10 | 春天的风景最美，到处都是鲜花和绿树。 | ✓  | ✓  |
| 11 | 老师建议我们先复习基础知识，再做练习题。 | ✓  | ✓  |
| 12 | 火车站离这里不远，走路大概十五分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 | ✗ → 火车站离这里不远，走路大概15分钟。 |
| 13 | 服务员问我们要不要加点辣椒油。 | ✗ → 服务员问我们要不要加点辣酱。 | ✓  |
| 14 | 我们的产品具有高质量和优秀的性能。 | ✓  | ✓  |
| 15 | 这部电影的剧情很精彩，值得推荐给大家。 | ✓  | ✓  |
| 16 | 他是一位非常出色的工程师，解决了很多难题... | ✓  | ✓  |
| 17 | 夏天的时候，孩子们喜欢去河边游泳。 | ✓  | ✓  |
| 18 | 这篇文章的重点是分析数据趋势和规律。 | ✓  | ✓  |
| 19 | 每年春节，全家人都会聚在一起吃年夜饭。 | ✓  | ✓  |
| 20 | 新款手机的功能越来越强大，价格也很合理。 | ✗ → 新款手机的功能越来越强大，价格也很。 | ✓  |

### 3.4 3 m Chinese speech

**CER** Anker 44.9% (144 errors in 321 characters) | Clip 43.9% (141 errors in 321 characters)

**Anker transcript**

> 这个项目的预算已经超过了原定计划。智能技术。我们的生活方式。请把窗户打开，房间太。他每天晚上都会看一个小时。这道菜的口味偏辣。老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。这边的风景。到处都是鲜花和绿。老师建议我们先复习基础。来做练习。火车站。走路大概15分。要不要加？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去。这篇文章的重点是分析数据趋势。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也。The Birch canoe slid on the smooth planks。Glue the sheet to the dark blue background。

*The service recognized 25 sentences and billed 126 seconds.*

**Clip transcript**

> 人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。The birch canoe slid on the smooth planks. the sheet to the dark blue background。It is easy to tell the depth of a well. 

*The service recognized 20 sentences and billed 128 seconds.*

**Sentence comparison**

| # | Reference | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 今天天气很好，我们去公园散步吧。 | ✗  | ✗  |
| 2 | 明天早上八点开会，请准时到场。 | ✗  | ✗  |
| 3 | 这个项目的预算已经超过了原定计划。 | ✓  | ✗  |
| 4 | 人工智能技术正在改变我们的生活方式。 | ✗  | ✓  |
| 5 | 请把窗户打开，房间太闷了。 | ✗ → 请把窗户打开，房间太。 | ✓  |
| 6 | 他每天晚上都会看一个小时的书。 | ✗ → 他每天晚上都会看一个小时。 | ✓  |
| 7 | 这道菜的口味偏辣，不太适合老人和小孩。 | ✗ → 这道菜的口味偏辣。 | ✓  |
| 8 | 会议结束后，我们需要整理一份详细的报告。 | ✓  | ✓  |
| 9 | 上周末我去了一趟上海，参观了几家博物馆。 | ✓  | ✓  |
| 10 | 春天的风景最美，到处都是鲜花和绿树。 | ✗  | ✓  |
| 11 | 老师建议我们先复习基础知识，再做练习题。 | ✗ → 老师建议我们先复习基础。 | ✓  |
| 12 | 火车站离这里不远，走路大概十五分钟。 | ✗  | ✗ → 火车站离这里不远，走路大概15分钟。 |
| 13 | 服务员问我们要不要加点辣椒油。 | ✗  | ✓  |
| 14 | 我们的产品具有高质量和优秀的性能。 | ✓  | ✓  |
| 15 | 这部电影的剧情很精彩，值得推荐给大家。 | ✓  | ✓  |
| 16 | 他是一位非常出色的工程师，解决了很多难题... | ✓  | ✓  |
| 17 | 夏天的时候，孩子们喜欢去河边游泳。 | ✗ → 夏天的时候，孩子们喜欢去。 | ✓  |
| 18 | 这篇文章的重点是分析数据趋势和规律。 | ✗ → 这篇文章的重点是分析数据趋势。 | ✓  |
| 19 | 每年春节，全家人都会聚在一起吃年夜饭。 | ✓  | ✓  |
| 20 | 新款手机的功能越来越强大，价格也很合理。 | ✗ → 新款手机的功能越来越强大，价格也。 | ✓  |


## 4. English speech recognition

The reference corpus contains 20 Harvard sentences. WER is the word error rate.

### 4.1 0.5 m English speech

**WER** Anker 25.0% (40 errors in 160 words) | Clip N/A (empty response)

**Anker transcript**

> 每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hogs were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. 

*The service recognized 19 sentences and billed 103 seconds.*

**Clip transcript**

> The service returned no transcript.

*The service recognized 0 sentences and billed 0 seconds.*

**Sentence comparison**

| # | Reference | Anker | Clip |
|--|---------|------|------|
| 1 | The birch canoe slid on the smooth  | ✓ | - |
| 2 | Glue the sheet to the dark blue bac | ✓ | - |
| 3 | It is easy to tell the depth of a w | ✓ | - |
| 4 | These days a chicken leg is a rare  | ✗ | - |
| 5 | Rice is often served in round bowls | ✓ | - |
| 6 | The juice of lemons makes fine punc | ✓ | - |
| 7 | The box was thrown beside the parke | ✓ | - |
| 8 | The hogs were fed chopped corn and  | ✓ | - |
| 9 | Four hours of steady work faced us. | ✓ | - |
| 10 | A large size in stockings is hard t | ✓ | - |
| 11 | The boy was there when the sun rose | ✓ | - |
| 12 | A rod is used to catch pink salmon. | ✓ | - |
| 13 | The source of the huge river is the | ✓ | - |
| 14 | Kick the ball straight and follow t | ✓ | - |
| 15 | Help the woman get back to her feet | ✓ | - |
| 16 | A pot of tea helps to pass the even | ✓ | - |
| 17 | Smoky fires lack flame and heat. | ✓ | - |
| 18 | The soft cushion broke the man's fa | ✗ | - |
| 19 | The salt breeze came across from th | ✗ | - |
| 20 | The girl at the booth sold fifty bo | ✗ | - |

### 4.2 1 m English speech

**WER** Anker 21.2% (34 errors in 160 words) | Clip 18.1% (29 errors in 160 words)

**Anker transcript**

> 新款手机的功能越来越强大，价格也很。The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hogs were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. the salt. 

*The service recognized 20 sentences and billed 103 seconds.*

**Clip transcript**

> The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hounds were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. 

*The service recognized 19 sentences and billed 101 seconds.*

**Sentence comparison**

| # | Reference | Anker | Clip |
|--|---------|------|------|
| 1 | The birch canoe slid on the smooth  | ✓ | ✓ |
| 2 | Glue the sheet to the dark blue bac | ✓ | ✓ |
| 3 | It is easy to tell the depth of a w | ✓ | ✓ |
| 4 | These days a chicken leg is a rare  | ✗ | ✗ |
| 5 | Rice is often served in round bowls | ✓ | ✓ |
| 6 | The juice of lemons makes fine punc | ✓ | ✓ |
| 7 | The box was thrown beside the parke | ✓ | ✓ |
| 8 | The hogs were fed chopped corn and  | ✓ | ✗ |
| 9 | Four hours of steady work faced us. | ✓ | ✓ |
| 10 | A large size in stockings is hard t | ✓ | ✓ |
| 11 | The boy was there when the sun rose | ✓ | ✓ |
| 12 | A rod is used to catch pink salmon. | ✓ | ✓ |
| 13 | The source of the huge river is the | ✓ | ✓ |
| 14 | Kick the ball straight and follow t | ✓ | ✓ |
| 15 | Help the woman get back to her feet | ✗ | ✓ |
| 16 | A pot of tea helps to pass the even | ✓ | ✓ |
| 17 | Smoky fires lack flame and heat. | ✓ | ✓ |
| 18 | The soft cushion broke the man's fa | ✓ | ✓ |
| 19 | The salt breeze came across from th | ✗ | ✓ |
| 20 | The girl at the booth sold fifty bo | ✗ | ✗ |

### 4.3 2 m English speech

**WER** Anker 28.1% (45 errors in 160 words) | Clip 25.6% (41 errors in 160 words)

**Anker transcript**

> The smooth planes. Glue the sheet to the dark blue backing. It is easy to tell the depth of a well. These days, a chicken leg is a rare. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the park truck. The hogs were fed chopped corn. Four hours of steady work faced us. A large size of stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the. Kick the ball straight and follow through. Help the woman get back. A pot of tea helps. Smoking fires like flame. The song. Of the man's fall. The salt breeze came across from the sea. The booth sold 50 bonds. 

*The service recognized 21 sentences and billed 101 seconds.*

**Clip transcript**

> It is easy to tell the depth of a well. These days, a chicken leg is a rare dish. Rice is often served in runnels. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The haunts were fed chopped corny garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A cup of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl at the booth sold 50 bonds. 38271954。

*The service recognized 19 sentences and billed 102 seconds.*

**Sentence comparison**

| # | Reference | Anker | Clip |
|--|---------|------|------|
| 1 | The birch canoe slid on the smooth  | ✗ | ✗ |
| 2 | Glue the sheet to the dark blue bac | ✗ | ✗ |
| 3 | It is easy to tell the depth of a w | ✓ | ✓ |
| 4 | These days a chicken leg is a rare  | ✗ | ✗ |
| 5 | Rice is often served in round bowls | ✓ | ✗ |
| 6 | The juice of lemons makes fine punc | ✓ | ✓ |
| 7 | The box was thrown beside the parke | ✗ | ✓ |
| 8 | The hogs were fed chopped corn and  | ✗ | ✗ |
| 9 | Four hours of steady work faced us. | ✓ | ✓ |
| 10 | A large size in stockings is hard t | ✗ | ✓ |
| 11 | The boy was there when the sun rose | ✓ | ✓ |
| 12 | A rod is used to catch pink salmon. | ✓ | ✓ |
| 13 | The source of the huge river is the | ✗ | ✓ |
| 14 | Kick the ball straight and follow t | ✓ | ✓ |
| 15 | Help the woman get back to her feet | ✗ | ✓ |
| 16 | A pot of tea helps to pass the even | ✗ | ✗ |
| 17 | Smoky fires lack flame and heat. | ✗ | ✓ |
| 18 | The soft cushion broke the man's fa | ✗ | ✓ |
| 19 | The salt breeze came across from th | ✓ | ✓ |
| 20 | The girl at the booth sold fifty bo | ✗ | ✗ |

### 4.4 3 m English speech

**WER** Anker 43.1% (69 errors in 160 words) | Clip 30.0% (48 errors in 160 words)

**Anker transcript**

> It's easy to tell the depth of a well. These days, a chicken leg is a rare. rice is often served in. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The haunts were then chopped corning. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. 明下。The source of the huge river is the. Kick the ball straight and follow through. Got it. A pot of tea helps to pass the. Smoky fires life flame. The song. The man's fault. The soul priest came across from the sea. Sold fifty bonds. 38271954。60492817。

*The service recognized 21 sentences and billed 101 seconds.*

**Clip transcript**

> These days, a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hounds were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A run is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl of the booth sold 50 bonds. 38271954。60492817。51937602。

*The service recognized 20 sentences and billed 101 seconds.*

**Sentence comparison**

| # | Reference | Anker | Clip |
|--|---------|------|------|
| 1 | The birch canoe slid on the smooth  | ✗ | ✗ |
| 2 | Glue the sheet to the dark blue bac | ✗ | ✗ |
| 3 | It is easy to tell the depth of a w | ✗ | ✗ |
| 4 | These days a chicken leg is a rare  | ✗ | ✗ |
| 5 | Rice is often served in round bowls | ✗ | ✓ |
| 6 | The juice of lemons makes fine punc | ✓ | ✓ |
| 7 | The box was thrown beside the parke | ✓ | ✓ |
| 8 | The hogs were fed chopped corn and  | ✗ | ✗ |
| 9 | Four hours of steady work faced us. | ✓ | ✓ |
| 10 | A large size in stockings is hard t | ✓ | ✓ |
| 11 | The boy was there when the sun rose | ✓ | ✓ |
| 12 | A rod is used to catch pink salmon. | ✗ | ✗ |
| 13 | The source of the huge river is the | ✗ | ✓ |
| 14 | Kick the ball straight and follow t | ✓ | ✓ |
| 15 | Help the woman get back to her feet | ✗ | ✓ |
| 16 | A pot of tea helps to pass the even | ✗ | ✓ |
| 17 | Smoky fires lack flame and heat. | ✗ | ✓ |
| 18 | The soft cushion broke the man's fa | ✗ | ✓ |
| 19 | The salt breeze came across from th | ✗ | ✓ |
| 20 | The girl at the booth sold fifty bo | ✗ | ✗ |


## 5. Digit recognition

The reference corpus contains 10 random eight-digit sequences.

### 5.1 0.5 m digit sequences

**Correct sequences** Anker 6/10 | Clip 7/10

| # | Reference digits | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 38271954 | ✓ | ✓ |
| 2 | 60492817 | ✓ | ✓ |
| 3 | 51937602 | ✓ | ✓ |
| 4 | 84260591 | ✓ | ✓ |
| 5 | 17359284 | ✓ | ✓ |
| 6 | 90641735 | ✓ | ✓ |
| 7 | 25814706 | ✗ (missing) | ✓ |
| 8 | 72946150 | ✗ (missing) | ✗ (missing) |
| 9 | 46083572 | ✗ (missing) | ✗ (missing) |
| 10 | 03718469 | ✗ (missing) | ✗ (missing) |

### 5.2 1 m digit sequences

**Correct sequences** Anker 8/10 | Clip 9/10

| # | Reference digits | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 38271954 | ✓ | ✓ |
| 2 | 60492817 | ✓ | ✓ |
| 3 | 51937602 | ✓ | ✓ |
| 4 | 84260591 | ✓ | ✓ |
| 5 | 17359284 | ✓ | ✓ |
| 6 | 90641735 | ✓ | ✓ |
| 7 | 25814706 | ✓ | ✓ |
| 8 | 72946150 | ✓ | ✓ |
| 9 | 46083572 | ✗ (missing) | ✓ |
| 10 | 03718469 | ✗ (missing) | ✗ (missing) |

### 5.3 2 m digit sequences

**Correct sequences** Anker 8/10 | Clip 8/10

| # | Reference digits | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 38271954 | ✗ (missing) | ✗ (missing) |
| 2 | 60492817 | ✓ | ✗ (missing) |
| 3 | 51937602 | ✓ | ✓ |
| 4 | 84260591 | ✓ | ✓ |
| 5 | 17359284 | ✓ | ✓ |
| 6 | 90641735 | ✓ | ✓ |
| 7 | 25814706 | ✓ | ✓ |
| 8 | 72946150 | ✗ (missing) | ✓ |
| 9 | 46083572 | ✓ | ✓ |
| 10 | 03718469 | ✓ | ✓ |

### 5.4 3 m digit sequences

**Correct sequences** Anker 5/10 | Clip 5/10

| # | Reference digits | Anker transcript | Clip transcript |
|--|---------|---------|---------|
| 1 | 38271954 | ✗ (missing) | ✗ (missing) |
| 2 | 60492817 | ✗ (missing) | ✗ (missing) |
| 3 | 51937602 | ✗ (missing) | ✗ (missing) |
| 4 | 84260591 | ✓ | ✗ (missing) |
| 5 | 17359284 | ✓ | ✓ |
| 6 | 90641735 | ✓ | ✓ |
| 7 | 25814706 | ✗ (missing) | ✓ |
| 8 | 72946150 | ✓ | ✓ |
| 9 | 46083572 | ✓ | ✓ |
| 10 | 03718469 | ✗ (missing) | ✗ (missing) |


## 6. Original conclusions

> **Reading the historical summary.** The summary below preserves the original interpretation. Some statements conflict with the detailed results. Section 2.2 shows a lower noise floor for Clip. At 3 m, section 3.4 reports CERs of 44.9% for Anker and 43.9% for Clip, and section 4.4 reports WERs of 43.1% and 30.0%. Clip returned no English transcript at 0.5 m. Use the detailed tables for the measured values.
| Metric | Anker D3200 | reSpeaker Clip | Original assessment |
|------|-----------|---------------|------|
| **SNR** | 6–13 dB | **20–26 dB** | Clip led by 10–14 dB. |
| **Dynamic range** | 27–33 dB | **44–52 dB** | Clip led by 15–19 dB. |
| **Noise floor** | **About 48 dB** | 39–44 dB | The summary credited Anker with a lower absolute noise floor. |
| **Bandwidth** | 3.9–6.1 kHz | 5.5–7.6 kHz | Clip had greater bandwidth. |
| **Chinese CER** | 14% at 0.5 m, 24% at 3 m | 12% at 0.5 m, 14% at 3 m | Clip performed better at longer distances. |
| **English WER** | 23–48% | 19–31% | The summary favored Clip across distances. |
| **Digit recognition** | 5–8/10 | 5–9/10 | Results were close. |
| **File size** | 9.5 MB | **6.2 MB** | Clip used 35% less space. |
| **Price** | ¥899 | TBD | Clip targeted a lower price. |

### Findings reported at the time

1. **Signal quality.** The summary credited Clip with a 10–14 dB advantage in SNR and 15–19 dB more dynamic range. It attributed the far-field improvement to AGC and merging the two microphones.

2. **High-frequency response.** At 0.5 m Anker had 10–29 dB more energy in the 3–8 kHz band. This could help consonant recognition, though the report attributed the limited benefit to Anker’s lower SNR.

3. **Chinese speech.** The summary described similar performance at 0.5–1 m with a CER of 4–14%. At 3 m it cited 24% for Anker and 14% for Clip. Anker performed particularly well at 2 m (4.7%).

4. **English speech.** The summary favored Clip at all distances and cited a WER of 48% for Anker and 31% for Clip at 3 m. It described Anker’s English results as weaker than its Chinese results.

5. **Digits.** Both devices recognized 6–9 of 10 sequences at 0.5–1 m and 5–8 at 2–3 m, with little difference between devices.

6. **Improvements proposed for the tested Clip build**
   - Reduce PDM hardware gain from +20 dB to +10 dB.
   - Revisit the +27.6 dB AGC gain, which raised the noise floor.
   - Address strong attenuation above 3 kHz, which affected Chinese consonant recognition.
