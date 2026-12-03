//
//  DependenciesManager.swift
//  Example-App
//
//  Created by Egzon Arifi on 13/10/2023.
//

import CryptoKit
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

  /// The library's token authentication key, for testing token-protected libraries. Empty means no token.
  /// A demo convenience: a real app signs tokens on its server and never ships this key.
  @AppStorage("tokenAuthenticationKey") var tokenAuthenticationKey = ""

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
  
  /// Signs an embed token for a video or live stream, as Bunny's token authentication expects:
  /// `SHA256_HEX(token_authentication_key + video_id + expiration)`. `nil` when no key is set.
  func playbackToken(for videoId: String, validFor lifetime: TimeInterval = 3600) -> (token: String, expires: Int64)? {
    let key = tokenAuthenticationKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return nil }
    let expires = Int64(Date().timeIntervalSince1970 + lifetime)
    let digest = SHA256.hash(data: Data("\(key)\(videoId)\(expires)".utf8))
    return (digest.map { String(format: "%02x", $0) }.joined(), expires)
  }

  private func updateAccessKey() {
    self.accessKey = storedAccessKey ?? ""
    self.tusVideoUploader = TUSVideoUploader.make(accessKey: accessKey)
    self.urlSessionVideoUploader = URLSessionVideoUploader.make(accessKey: accessKey)
    self.bunnyStreamAPI = BunnyStreamAPI.make(accessKey: accessKey)
  }
}
