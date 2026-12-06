import SwiftUI
import UIKit

/// 大图预览使用系统 UIScrollView 的缩放和平移，不引入图片浏览第三方库。
/// 预览只接收已经解码的有界图片，不会因放大手势重新下载或把 Bearer 发送到外站。
@MainActor
struct ChatImagePreviewView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ChatZoomableImage(image: image)
                .background(Color.black)
                .navigationTitle("图片预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .safeAreaInset(edge: .bottom) {
                    Text("双指缩放，拖动查看图片")
                        .foregroundStyle(.white)
                        .padding(.vertical, Tokens.Spacing.sm)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                }
        }
    }
}

@MainActor
private struct ChatZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.bouncesZoom = true
        scroll.backgroundColor = .black
        let imageView = context.coordinator.imageView
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "图片大图，可双指缩放"
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)
        // 图片初始画布与可见区域一致；缩放时 scrollView 根据 delegate 返回的视图管理内容范围。
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
        return scroll
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.imageView.image = image
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let imageView = UIImageView()
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    }
}
