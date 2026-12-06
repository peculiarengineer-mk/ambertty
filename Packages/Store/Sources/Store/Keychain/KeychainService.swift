import Foundation

/// Keychain service names shared by the app and its tests.
public enum KeychainService {
    public static let knownHosts = "termapp.knownhosts"
    public static let hostPassword = "termapp.hostpassword"
    public static let vncPassword = "com.peculiarengineer.termapp.vnc-password"
}
