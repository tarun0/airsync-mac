//
//  AppsView.swift
//  AirSync
//
//  Created by Sameera Sandakelum on 2025-08-07.
//

import SwiftUI

struct AppsView: View {
    @ObservedObject private var multi = ConnectedDevices.shared // MULTI-DEVICE
    var body: some View {
        if multi.list.count > 1 { DeviceAppSections() } else {
            AppGridView()
        }
    }
}

#Preview {
    AppsView()
}
