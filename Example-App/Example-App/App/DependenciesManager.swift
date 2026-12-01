//
//  DependenciesManager.swift
//  Example-App
//
//  Created by Egzon Arifi on 13/10/2023.
//

import Foundation
import SwiftUI
import BunnyStreamUploader
import BunnyStreamAPI
import BunnyStreamPlayer

class DependenciesManager: ObservableObject {
  @AppStorage("accessKey") var storedAccessKey: String? {
    didSet { updateAccessKey() }
  }
  @Published var accessKey: String
  
  @AppStorage("libraryId") var libraryId: Int = .zero

  /// CMCD v2 event mode, for QA against a staging collector. Off by default, as in the SDK.
  @AppStorage("cmcdEventMode") var cmcdEventMode = false
  /// Collector URL; empty means Bunny's production collector.
  @AppStorage("cmcdCollectorURL") var cmcdCollectorURL = ""
  /// Basic auth for a staging collector. A demo convenience: a real app keeps secrets in the Keychain.
  @AppStorage("cmcdCollectorUser") var cmcdCollectorUser = ""
  @AppStorage("cmcdCollectorPassword") var cmcdCollectorPassword = ""
  
  var tusVideoUploader: TUSVideoUploader
  var urlSessionVideoUploader: URLSessionVideoUploader
  var bunnyStreamAPI: BunnyStreamAPI
  
  init() {
    let initialKey: String = UserDefaults.standard.string(forKey: "accessKey") ?? ""
    self.accessKey = initialKey
    self.tusVideoUploader = TUSVideoUploader.make(accessKey: initialKey)
    self.urlSessionVideoUploader = URLSessionVideoUploader.make(accessKey: initialKey)
    self.bunnyStreamAPI = BunnyStreamAPI.make(accessKey: initialKey)
    applyCMCDConfiguration()
  }

  /// Hands the CMCD settings to the SDK. Applies to players created afterwards.
  func applyCMCDConfiguration() {
    CMCDConfiguration.isEventModeEnabled = cmcdEventMode
    let collector = URL(string: cmcdCollectorURL.trimmingCharacters(in: .whitespacesAndNewlines))
    let isHTTP = ["http", "https"].contains(collector?.scheme?.lowercased() ?? "")
    CMCDConfiguration.eventEndpoint = isHTTP ? collector! : CMCDConfiguration.defaultEventEndpoint
    let user = cmcdCollectorUser.trimmingCharacters(in: .whitespacesAndNewlines)
    CMCDConfiguration.eventBasicAuth = user.isEmpty ? nil : CMCDBasicAuth(user: user, password: cmcdCollectorPassword)
  }
  
  private func updateAccessKey() {
    self.accessKey = storedAccessKey ?? ""
    self.tusVideoUploader = TUSVideoUploader.make(accessKey: accessKey)
    self.urlSessionVideoUploader = URLSessionVideoUploader.make(accessKey: accessKey)
    self.bunnyStreamAPI = BunnyStreamAPI.make(accessKey: accessKey)
  }
}
