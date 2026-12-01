import SwiftUI

/// 브랜드 키트 v1의 비행기 친구. 바탕과 자세마다 키트가 정한 파일을 그대로 쓰고 색을 다시 칠하지 않는다.
/// 키트 기준으로 49pt 이상 자리만 이 판을 쓴다. 48pt 이하 자리는 키트의 작은 크기용 판을 따로 넣어야 한다.
struct PlaneFriend: View {
  enum Art: String, CaseIterable {
    /// 화면 바탕 위: 라이트는 기본 판, 다크는 하늘 면용 판(키트의 어두운 바탕 규칙).
    case page = "FriendPage"
    /// 진한 하늘(브랜드) 면 위.
    case onSky = "FriendOnSky"
    /// 밝은 하늘 송금표 위, 확정 전.
    case base = "FriendBase"
    /// 밝은 하늘 송금표 위, 확정본(완료 자세).
    case lift = "FriendLift"
  }

  let art: Art
  let size: CGFloat

  var body: some View {
    Image(decorative: art.rawValue).resizable().scaledToFit().frame(width: size, height: size)
  }
}
