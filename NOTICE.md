# NOTICE

이 레포의 일부 코드는 아래 오픈소스 프로젝트의 구조를 참고해 새로 작성했습니다.

## Unison

- 출처: https://github.com/Venu005/unison
- 참고한 부분: `android/core/.../mirror/MirrorRules.kt` 의 `SendPolicy`(송신 대기열이 밀리면 영상을 다음 키프레임까지 버리고, 대기열이 풀릴 때 키프레임을 한 번 더 요청하는 규칙)
- 이 레포에서 해당하는 파일: `mac/Sources/DeckCore/SendPolicy.swift`
- 라이선스 원문:

```
MIT License

Copyright (c) 2026 Venu005

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## CGVirtualDisplayPrivate.h

`mac/Sources/CGVirtualDisplayPrivate/include/CGVirtualDisplayPrivate.h` 는 macOS CoreGraphics 의 비공개 클래스(CGVirtualDisplay 등) 선언만 담은 헤더다. 처음 작성자는 Khaos Tian(VirtualDisplayExp, 2021)이고, 이 레포는 같은 선언을 MIT 라이선스로 배포되는 DeskPad(https://github.com/Stengo/DeskPad, Copyright (c) 2022 Bastian Andelefski)에 들어 있는 사본을 기준으로 옮겼다. DeskPad 의 MIT 고지는 위 절과 같은 조건을 따른다.
