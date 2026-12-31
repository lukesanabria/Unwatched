//
//  RowMenuData.swift
//  Unwatched
//

import SwiftUI
import SwiftData
import UnwatchedShared

extension EnvironmentValues {
    @Entry var rowMenuTags: [Tag]?
}

struct RowMenuDataModifier: ViewModifier {
    @Query(filter: Tag.includeMode, sort: \Tag.order) private var tags: [Tag]

    func body(content: Content) -> some View {
        content
            .environment(\.rowMenuTags, tags.filter { !$0.isDeleted })
    }
}

extension View {
    func provideRowMenuData() -> some View {
        modifier(RowMenuDataModifier())
    }
}
