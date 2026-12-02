interface Window {
    webkit: { messageHandlers: { agentBar: { postMessage(args: string[]): Promise<any> } } };
    showTab(name: string): Promise<void>;
    refreshPanel(): Promise<void>;
}
